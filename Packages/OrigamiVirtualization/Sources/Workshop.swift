import Foundation
import OrigamiCore
@preconcurrency import Virtualization

/// L'atelier : la VM Linux dans laquelle Origami plie ses modèles (conteneurs, environnements).
/// Toutes les opérations Virtualization.framework passent par une file série dédiée.
public final class Workshop: NSObject, @unchecked Sendable, VZVirtualMachineDelegate {
    public enum State: String, Sendable {
        case stopped, starting, running, paused, stopping, failed
    }

    public let configuration: WorkshopConfiguration
    private let queue = DispatchQueue(label: "dev.origami.workshop")
    private var machine: VZVirtualMachine?
    private var console: FileHandle?
    private let lock = NSLock()
    private var _state: State = .stopped
    private var stateObservers: [@Sendable (State, String?) -> Void] = []

    public init(configuration: WorkshopConfiguration) {
        self.configuration = configuration
    }

    public var state: State {
        lock.withLock { _state }
    }

    /// Appelé à chaque changement d'état (avec le message d'erreur éventuel).
    public func observe(_ observer: @escaping @Sendable (State, String?) -> Void) {
        lock.withLock { stateObservers.append(observer) }
    }

    private func set(_ state: State, _ message: String? = nil) {
        let observers = lock.withLock { () -> [@Sendable (State, String?) -> Void] in
            _state = state
            return stateObservers
        }
        observers.forEach { $0(state, message) }
    }

    // MARK: Cycle de vie

    public func start() async throws {
        try configuration.validate()
        try configuration.prepareDataDisk()
        FileManager.default.createFile(atPath: configuration.consoleLogPath, contents: nil, attributes: [.posixPermissions: 0o600])
        chmod(configuration.consoleLogPath, 0o600)
        let console = try FileHandle(forWritingTo: URL(fileURLWithPath: configuration.consoleLogPath))
        let vzConfiguration = try configuration.makeVirtualMachineConfiguration(console: console)
        self.console = console
        set(.starting)

        let pending = PendingConfiguration(value: vzConfiguration)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let machine = VZVirtualMachine(configuration: pending.value, queue: self.queue)
                machine.delegate = self
                self.machine = machine
                machine.start { result in
                    switch result {
                    case .success:
                        self.set(.running)
                        continuation.resume()
                    case .failure(let error):
                        self.set(.failed, error.localizedDescription)
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Demande un arrêt propre à l'invité (Docker arrête les conteneurs, le disque est démonté),
    /// puis force l'arrêt après `timeout` secondes.
    public func stop(timeout: TimeInterval = 30) async {
        await resume()
        guard state == .running || state == .starting else { return }
        set(.stopping)
        if let control = try? await connect(toGuestPort: WorkshopConfiguration.controlPort) {
            control.close()
        } else {
            queue.async {
                guard let machine = self.machine else { return }
                if machine.canRequestStop { try? machine.requestStop() }
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while state == .stopping, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard state == .stopping else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let machine = self.machine, machine.canStop else {
                    continuation.resume()
                    return
                }
                machine.stop { _ in continuation.resume() }
            }
        }
        set(.stopped)
    }

    // MARK: Sommeil (voir `Slumber`)

    /// Met la VM en pause : ses processeurs s'arrêtent, sa mémoire reste en place.
    public func pause() async -> Bool {
        guard state == .running else { return false }
        let paused = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            queue.async {
                guard let machine = self.machine, machine.canPause else { return continuation.resume(returning: false) }
                machine.pause { result in
                    if case .success = result { continuation.resume(returning: true) } else { continuation.resume(returning: false) }
                }
            }
        }
        if paused { set(.paused) }
        return paused
    }

    /// Reprend une VM en pause (sans effet sinon). Plusieurs appels simultanés n'en font qu'une reprise.
    public func resume() async {
        guard state == .paused else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let machine = self.machine, machine.state == .paused, machine.canResume else {
                    return continuation.resume()
                }
                machine.resume { _ in continuation.resume() }
            }
        }
        if state == .paused { set(.running) }
    }

    // MARK: vsock

    /// Ouvre une connexion vsock vers un port de l'invité. Si la VM dort, `wake` la reprend (connexion
    /// venue du Mac) ; sinon la connexion attend son réveil (tâche de fond du moteur, qui ne doit pas
    /// la réveiller). La connexion doit rester en vie tant que son descripteur est utilisé.
    public func connect(toGuestPort port: UInt32, wake: Bool = true) async throws -> VZVirtioSocketConnection {
        if wake {
            await resume()
        } else {
            while state == .paused { try await Task.sleep(for: .milliseconds(500)) }
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let device = self.machine?.socketDevices.first as? VZVirtioSocketDevice else {
                    continuation.resume(throwing: OrigamiError.notFound("périphérique vsock de l'atelier"))
                    return
                }
                device.connect(toPort: port) { result in
                    continuation.resume(with: result)
                }
            }
        }
    }

    // MARK: Ballon mémoire (M7)

    /// Cible actuelle du ballon : mémoire laissée à l'invité (octets), nil si la VM ne tourne pas.
    public func memoryBalloonTarget() async -> UInt64? {
        await withCheckedContinuation { continuation in
            queue.async {
                let device = self.machine?.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice
                continuation.resume(returning: device?.targetVirtualMachineMemorySize)
            }
        }
    }

    /// Fixe la mémoire laissée à l'invité : en dessous de la taille configurée, le ballon se gonfle
    /// dans la VM et la mémoire correspondante revient à macOS. Arrondi au Mio inférieur, borné.
    public func setMemoryBalloonTarget(_ bytes: UInt64) async {
        let configured = configuration.memoryMiB * 1024 * 1024
        let target = min(max(bytes, 512 * 1024 * 1024), configured) / (1024 * 1024) * (1024 * 1024)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if let device = self.machine?.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice {
                    device.targetVirtualMachineMemorySize = target
                }
                continuation.resume()
            }
        }
    }

    // MARK: VZVirtualMachineDelegate

    public func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        set(.stopped)
    }

    public func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        set(.failed, error.localizedDescription)
    }
}

extension VZVirtioSocketConnection: @retroactive @unchecked Sendable {}

/// La configuration est construite ici puis confiée à la file de l'atelier, seule à l'utiliser ensuite.
private struct PendingConfiguration: @unchecked Sendable {
    let value: VZVirtualMachineConfiguration
}
