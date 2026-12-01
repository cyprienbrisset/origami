import Foundation
import OrigamiCore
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
    let relay = SocketRelay(socketPath: path) {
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
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let count = read(client, &reply, reply.count)
    close(client)

    #expect(count > 0)
    #expect(String(decoding: reply[0..<max(count, 0)], as: UTF8.self) == "PLI VALLÉE")

    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
}

@Test func guestAddressIsFoundByNormalisedMAC() {
    let leases = """
    {
    \tname=autre
    \tip_address=192.168.64.5
    \thw_address=1,aa:bb:cc:dd:ee:ff
    }
    {
    \tip_address=192.168.64.2
    \thw_address=1,ca:1:ed:51:84:7d
    }
    """
    #expect(GuestAddress.parse(leases, mac: "ca:01:ed:51:84:7d") == "192.168.64.2")
    #expect(GuestAddress.parse(leases, mac: "00:00:00:00:00:01") == nil)
}

/// Bout en bout : un faux invité écoute en IPv4 sur 127.0.0.1:P ; le relais, qui ne peut alors
/// ouvrir que [::1]:P, doit transmettre une connexion IPv6 vers l'invité.
@Test func portForwarderRelaysLoopbackToGuest() throws {
    let guest = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(guest, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    listen(guest, 4)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(guest, $0, &length) } }
    let port = Int(UInt16(bigEndian: address.sin_port))
    Thread.detachNewThread {
        let client = accept(guest, nil, nil)
        _ = "pong".withCString { write(client, $0, 4) }
        close(client)
    }

    let forwarder = PortForwarder(guestAddress: "127.0.0.1")
    defer { forwarder.closeAll(); close(guest) }
    #expect(forwarder.ensure([port]).isEmpty)
    #expect(forwarder.forwardedPorts == [port])

    let client = socket(AF_INET6, SOCK_STREAM, 0)
    var target = sockaddr_in6()
    target.sin6_family = sa_family_t(AF_INET6)
    target.sin6_port = in_port_t(port).bigEndian
    target.sin6_addr = in6addr_loopback
    let connected = withUnsafePointer(to: &target) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
    }
    #expect(connected == 0)
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var reply = [UInt8](repeating: 0, count: 8)
    let count = read(client, &reply, reply.count)
    close(client)
    #expect(String(decoding: reply[0..<max(count, 0)], as: UTF8.self) == "pong")

    forwarder.ensure([])
    #expect(forwarder.forwardedPorts.isEmpty)
}
