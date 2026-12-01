import Foundation
import OrigamiCore
@preconcurrency import Virtualization

/// L'atelier : la VM Linux dans laquelle Origami plie ses modèles (conteneurs, environnements).
/// Toutes les opérations Virtualization.framework passent par une file série dédiée.
public final class Workshop: NSObject, @unchecked Sendable, VZVirtualMachineDelegate {
    public enum State: String, Sendable {
        case stopped, starting, running, stopping, failed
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

    // MARK: vsock

    /// Ouvre une connexion vsock vers un port de l'invité. La connexion doit rester
    /// en vie tant que son descripteur est utilisé.
    public func connect(toGuestPort port: UInt32) async throws -> VZVirtioSocketConnection {
        try await withCheckedThrowingContinuation { continuation in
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
