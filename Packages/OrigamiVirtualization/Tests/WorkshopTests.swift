import Foundation
import OrigamiCore
import Synchronization
import Testing
@testable import OrigamiVirtualization

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("origami-vm-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func configuration(in root: URL) throws -> WorkshopConfiguration {
    let kernel = root.appendingPathComponent("vmlinuz")
    FileManager.default.createFile(atPath: kernel.path, contents: Data("noyau".utf8))
    FileManager.default.createFile(atPath: root.appendingPathComponent("rootfs.img").path, contents: Data(count: 4096))
    var configuration = WorkshopConfiguration.standard(home: root)
    configuration.kernelPath = kernel.path
    configuration.initialRamdiskPath = nil
    configuration.dataDiskGiB = 4
    return configuration
}

@Test func standardConfigurationIsValidOnceTheKernelExists() throws {
    let root = try temporaryDirectory()
    let config = try configuration(in: root)
    try config.validate()
    #expect(config.cpus >= 2 && config.cpus <= 8)
    #expect(config.shares.map(\.tag) == ["home"])
    #expect(config.dataDiskPath.hasSuffix(".origami/data/disk.img"))
}

@Test func invalidValuesAreRejected() throws {
    let root = try temporaryDirectory()
    var config = try configuration(in: root)

    config.cpus = 10_000
    #expect(throws: OrigamiError.self) { try config.validate() }

    config = try configuration(in: root)
    config.memoryMiB = 128
    #expect(throws: OrigamiError.self) { try config.validate() }

    config = try configuration(in: root)
    config.macAddress = "pas-une-adresse"
    #expect(throws: OrigamiError.self) { try config.validate() }

    config = try configuration(in: root)
    config.shares.append(.init(tag: "home", path: root.path))
    #expect(throws: OrigamiError.self) { try config.validate() }

    config = try configuration(in: root)
    config.shares = [.init(tag: "racine", path: "/")]
    #expect(throws: OrigamiError.self) { try config.validate() }

    config = try configuration(in: root)
    config.kernelPath = root.appendingPathComponent("absent").path
    #expect(throws: OrigamiError.notFound(config.kernelPath)) { try config.validate() }
}

@Test func dataDiskIsSparse() throws {
    let root = try temporaryDirectory()
    let config = try configuration(in: root)
    try config.prepareDataDisk()

    let attributes = try FileManager.default.attributesOfItem(atPath: config.dataDiskPath)
    let expected: UInt64 = 4 << 30
    let size = (attributes[.size] as? NSNumber)?.uint64Value
    #expect(size == expected)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
    let allocated = try URL(fileURLWithPath: config.dataDiskPath).resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0
    #expect(allocated < 10 * 1024 * 1024, "le disque ne doit occuper que l'espace écrit")
}

@Test func configurationRoundTripsThroughJSON() throws {
    let root = try temporaryDirectory()
    let config = try configuration(in: root)
    let decoded = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONEncoder().encode(config))
    #expect(decoded == config)
}

/// Le relais transmet les octets dans les deux sens vers le service amont (ici un écho).
@Test func relayForwardsBothWays() async throws {
    let root = try temporaryDirectory()
    let path = root.appendingPathComponent("relay.sock").path

    final class Holder {}
    let relay = SocketRelay(socketPath: path) { _ in
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw OrigamiError.storage("socketpair") }
        let service = pair[1]
        // Service amont : renvoie chaque octet en majuscules.
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = read(service, &buffer, buffer.count)
                guard count > 0 else { break }
                let upper = Array(String(decoding: buffer[0..<count], as: UTF8.self).uppercased().utf8)
                _ = write(service, upper, upper.count)
            }
            close(service)
        }
        return (pair[0], Holder())
    }
    try relay.start()
    defer { relay.stop() }

    let client = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: path.utf8)
        buffer[path.utf8.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    #expect(connected == 0)

    let message = Array("pli vallée".utf8)
    _ = write(client, message, message.count)
    var reply = [UInt8](repeating: 0, count: 64)
    // 10 s : la suite lance en parallèle des tests Git qui occupent le pool partagé.
    var timeout = timeval(tv_sec: 10, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let count = read(client, &reply, reply.count)
    close(client)

    #expect(count > 0)
    #expect(String(decoding: reply[0..<max(count, 0)], as: UTF8.self) == "PLI VALLÉE")

    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
}

/// Un service du Mac écoute déjà sur 127.0.0.1:P : le port ne doit pas être relayé du tout,
/// même si ::1 est libre (sinon les clients IPv6 de ce service seraient détournés).
@Test func portForwarderNeverHijacksAnExistingService() throws {
    let service = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
    _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(service, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    listen(service, 4)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(service, $0, &length) } }
    let port = Int(UInt16(bigEndian: address.sin_port))
    defer { close(service) }

    let forwarder = PortForwarder { _ in throw CancellationError() }
    defer { forwarder.closeAll() }
    #expect(forwarder.ensure([port]) == [port])
    #expect(forwarder.forwardedPorts.isEmpty)
    // Valeurs hors limites ignorées sans planter.
    #expect(forwarder.ensure([0, 70_000, -1]).isEmpty)
}

@Test func forwarderWaitsForTheGuest() {
    let forwarder = PortForwarder()
    #expect(forwarder.ensure([45_678]).isEmpty)
    #expect(forwarder.forwardedPorts.isEmpty, "aucun port ouvert tant que l'invité n'est pas joignable")
}

/// Le relais transmet le flux au tunnel ouvert pour le port demandé (ici une paire de sockets locale).
@Test func forwarderDialsTheRequestedPort() async throws {
    final class Pair { let fds: [Int32]; init(_ fds: [Int32]) { self.fds = fds }; deinit { fds.forEach { close($0) } } }
    let dialed = Mutex<[Int]>([])
    let remote = Mutex<Int32>(-1)
    let forwarder = PortForwarder { port in
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        dialed.withLock { $0.append(port) }
        remote.withLock { $0 = fds[1] }
        return (fds[0], Pair([fds[0]]))
    }
    defer { forwarder.closeAll() }
    let port = 48_000 + Int.random(in: 0..<1000)
    #expect(forwarder.ensure([port]).isEmpty)

    let client = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(client) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    #expect(connected == 0)
    _ = write(client, "ping", 4)
    for _ in 0..<50 where remote.withLock({ $0 }) < 0 { try await Task.sleep(for: .milliseconds(20)) }
    var buffer = [UInt8](repeating: 0, count: 4)
    let count = read(remote.withLock { $0 }, &buffer, 4)
    #expect(count == 4 && String(decoding: buffer, as: UTF8.self) == "ping")
    #expect(dialed.withLock { $0 } == [port])
    close(remote.withLock { $0 })
}

/// Un port retiré est réellement libéré (il peut être réouvert aussitôt par un autre service).
@Test func removedPortsAreReleased() throws {
    let forwarder = PortForwarder { _ in throw CancellationError() }
    let port = 47_000 + Int.random(in: 0..<1000)
    #expect(forwarder.ensure([port]).isEmpty)
    #expect(forwarder.forwardedPorts == [port])
    forwarder.ensure([])
    Thread.sleep(forTimeInterval: 0.6)

    let probe = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(probe) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(probe, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    #expect(bound == 0, "le port doit être libre après retrait")
}

@Test func denseMemoryIsOnByDefaultAndReachesTheKernel() throws {
    let root = try temporaryDirectory()
    var config = try configuration(in: root)
    #expect(config.denseMemory)
    #expect(config.effectiveCommandLine.hasSuffix(" origami.dense=1"))
    config.denseMemory = false
    #expect(!config.effectiveCommandLine.contains("origami.dense"))

    // Une configuration écrite avant l'option reste lisible et passe en mémoire dense.
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
    json.removeValue(forKey: "denseMemory")
    let legacy = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(legacy.denseMemory)
}

@Test func volumesDiskIsCreatedForLegacyConfigurations() throws {
    let root = try temporaryDirectory()
    let config = try configuration(in: root)
    #expect(config.volumesDiskPath.hasSuffix(".origami/data/volumes.img"))
    #expect(config.volumesDiskGiB == 64)

    // Un engine.json écrit avant le disque des volumes reste lisible : le disque est ajouté au besoin.
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
    json.removeValue(forKey: "volumesDiskPath")
    json.removeValue(forKey: "volumesDiskGiB")
    let legacy = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(legacy == config)

    var small = legacy
    small.volumesDiskGiB = 4
    try small.prepareDataDisk()
    let attributes = try FileManager.default.attributesOfItem(atPath: small.volumesDiskPath)
    #expect((attributes[.size] as? NSNumber)?.uint64Value == 4 << 30)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)

    small.volumesDiskPath = small.dataDiskPath
    #expect(throws: OrigamiError.self) { try small.validate() }
    small = legacy
    small.volumesDiskGiB = 1
    #expect(throws: OrigamiError.self) { try small.validate() }
}

@Test func deepFoldingDefaultsAndZramReachTheKernel() throws {
    let root = try temporaryDirectory()
    var config = try configuration(in: root)
    #expect(config.zramPercent == 50)
    #expect(config.effectiveCommandLine.contains(" origami.zram=50"))
    #expect(config.effectiveCommandLine.contains(" psi=1 "))
    #expect(config.pageCacheMiB == 512 && config.effectiveCommandLine.contains(" origami.cache=512"))
    #expect(config.deepFolding.hibernateAfterMinutes == 15 && !config.deepFolding.memoryBalloon)
    config.zramPercent = 0
    #expect(config.effectiveCommandLine.contains(" origami.zram=0"))
    try config.validate()

    config.zramPercent = 500
    #expect(throws: OrigamiError.self) { try config.validate() }
    config.zramPercent = 50
    config.pageCacheMiB = -1
    #expect(throws: OrigamiError.self) { try config.validate() }
    config.pageCacheMiB = 0
    #expect(config.effectiveCommandLine.contains(" origami.cache=0"))
    config.deepFolding.activeCPUWeight = 0
    #expect(throws: OrigamiError.self) { try config.validate() }
}

@Test func olderConfigurationsGainDeepFoldingDefaults() throws {
    let root = try temporaryDirectory()
    let config = try configuration(in: root)
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
    object.removeValue(forKey: "zramPercent")
    object.removeValue(forKey: "pageCacheMiB")
    object["deepFolding"] = ["hibernateAfterMinutes": 0, "memoryBalloon": true]
    let decoded = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(decoded.zramPercent == 50 && decoded.pageCacheMiB == 512)
    #expect(decoded.deepFolding.hibernateAfterMinutes == 0 && decoded.deepFolding.memoryBalloon)
    #expect(decoded.deepFolding.activeCPUWeight == 1000 && decoded.deepFolding.balloonReserveMiB == 768)
}

@Test func portTrafficIsCountedWithWakeDelays() {
    let forwarder = PortForwarder()
    forwarder.record(port: 8080)
    forwarder.record(port: 8080, wakeDelay: .milliseconds(12))
    let traffic = forwarder.trafficByPort[8080]
    #expect(traffic?.connections == 2 && traffic?.wakes == 1 && traffic?.lastWakeDelay == .milliseconds(12))
    #expect(forwarder.trafficByPort[9090] == nil)
}

@Test func bundledGuestIsInstalledOnceAndUpdatedWhenItChanges() throws {
    let root = try temporaryDirectory()
    let bundle = root.appendingPathComponent("Origami.app/Contents")
    let resources = bundle.appendingPathComponent("Resources/guest")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bundle.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try Data("noyau-1".utf8).write(to: resources.appendingPathComponent("vmlinuz"))
    try Data("systeme-1".utf8).write(to: resources.appendingPathComponent("rootfs.img"))

    let source = try #require(GuestInstaller.bundledGuest(executable: bundle.appendingPathComponent("MacOS/origami-engine")))
    let target = root.appendingPathComponent("home/.origami/guest")
    // Ancien système invité (Alpine) : son image de démarrage est retirée.
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try Data("ancien".utf8).write(to: target.appendingPathComponent("initramfs"))
    #expect(try GuestInstaller.install(from: source, to: target) == ["vmlinuz", "rootfs.img"])
    #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("initramfs").path))
    #expect(try GuestInstaller.install(from: source, to: target).isEmpty)
    try Data("noyau-2".utf8).write(to: resources.appendingPathComponent("vmlinuz"))
    #expect(try GuestInstaller.install(from: source, to: target) == ["vmlinuz"])
    #expect(try String(contentsOf: target.appendingPathComponent("vmlinuz"), encoding: .utf8) == "noyau-2")
    // Ressources incomplètes : rien d'embarqué.
    try FileManager.default.removeItem(at: resources.appendingPathComponent("rootfs.img"))
    #expect(GuestInstaller.bundledGuest(executable: bundle.appendingPathComponent("MacOS/origami-engine")) == nil)
}

@Test func aTrialEngineRootKeepsItsOwnKernelAndDisks() {
    let trial = WorkshopConfiguration.standard(home: URL(fileURLWithPath: "/Users/moi"), root: URL(fileURLWithPath: "/Users/moi/.origami-test"))
    for path in [trial.kernelPath, trial.dataDiskPath, trial.volumesDiskPath, trial.consoleLogPath] {
        #expect(path.hasPrefix("/Users/moi/.origami-test/"))
    }
}

@Test func systemImageBootsWithoutInitramfsFromAReadOnlyThirdDisk() throws {
    let root = try temporaryDirectory()
    var config = try configuration(in: root)
    try FileManager.default.removeItem(atPath: config.systemImagePath)
    config.initialRamdiskPath = root.appendingPathComponent("initramfs").path
    #expect(!config.usesSystemImage)
    #expect(!config.effectiveCommandLine.contains("root="))
    try Data(count: 4096).write(to: URL(fileURLWithPath: config.systemImagePath))
    #expect(config.usesSystemImage)
    #expect(config.effectiveCommandLine.contains("root=/dev/vdc rootfstype=squashfs ro init=/sbin/origami-init"))
    // L'ancienne image de démarrage n'est plus exigée.
    try config.validate()
}

@Test func diskSynchronizationDefaultsToFsyncAndIsRead() throws {
    let root = try temporaryDirectory()
    var config = try configuration(in: root)
    #expect(config.diskSynchronization == .fsync)
    config.diskSynchronization = .full
    let decoded = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONEncoder().encode(config))
    #expect(decoded.diskSynchronization == .full)
    // Configuration ancienne, sans la clé : fsync.
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
    object["diskSynchronization"] = nil
    let legacy = try JSONDecoder().decode(WorkshopConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(legacy.diskSynchronization == .fsync)
}
