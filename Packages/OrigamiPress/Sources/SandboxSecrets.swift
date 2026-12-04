import CryptoKit
import Foundation
import OrigamiDomain
import OrigamiCore
import Security

/// Secrets de développement d'un bac à sable (`--dev-secrets`) : des valeurs jetables, générées à
/// la volée au format que le nom du secret laisse attendre. Jamais écrites dans le trousseau.
///
/// | Nom du secret | Valeur générée |
/// |---|---|
/// | contient `private-key` | clé privée RSA 2048 (PEM PKCS#8) ; le `public-key` du même nom reçoit la clé publique (PEM SPKI) |
/// | contient aussi `wakatoken` | la même chose, en base64 du PEM sur une seule ligne |
/// | contient `jwk` | JWK Ed25519 privée (`kty: OKP`, `kid`) |
/// | contient `encryption-key` ou `hex` | 64 caractères hexadécimaux (32 octets) |
/// | contient `pepper` | 32 octets en base64 |
/// | autre | 32 octets en base64url, sans remplissage |
public enum DevSecrets {
    /// Valeur pour `name`. `companion` : valeur déjà générée pour la clé privée associée à une clé
    /// publique (`x-public-key` ↔ `x-private-key`), d'où la clé publique est tirée.
    public static func generate(_ name: String, companion: String? = nil) throws -> String {
        let lower = name.lowercased()
        if lower.contains("public-key") || lower.contains("public_key") {
            let wrapped = lower.contains("wakatoken")
            let privatePEM = try companion.map { wrapped ? String(decoding: Data(base64Encoded: $0) ?? Data(), as: UTF8.self) : $0 }
                ?? rsaPrivatePEM()
            let pem = try rsaPublicPEM(fromPrivate: privatePEM)
            return wrapped ? Data(pem.utf8).base64EncodedString() : pem
        }
        if lower.contains("private-key") || lower.contains("private_key") {
            let pem = try rsaPrivatePEM()
            return lower.contains("wakatoken") ? Data(pem.utf8).base64EncodedString() : pem
        }
        if lower.contains("jwk") { return ed25519JWK() }
        if lower.contains("encryption-key") || lower.contains("encryption_key") || lower.contains("hex") {
            return random(32).map { String(format: "%02x", $0) }.joined()
        }
        if lower.contains("pepper") { return random(32).base64EncodedString() }
        return base64URL(random(32))
    }

    /// Nom de la clé privée associée à une clé publique (`api-public-key` → `api-private-key`).
    public static func privateCounterpart(of name: String) -> String? {
        for (from, to) in [("public-key", "private-key"), ("public_key", "private_key"), ("PUBLIC_KEY", "PRIVATE_KEY")]
        where name.contains(from) {
            return name.replacingOccurrences(of: from, with: to)
        }
        return nil
    }

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "générateur aléatoire indisponible")
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: RSA

    /// Clé RSA 2048 éphémère (jamais rangée dans le trousseau), en PEM PKCS#8.
    static func rsaPrivatePEM() throws -> String {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrIsPermanent as String: false,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let pkcs1 = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw OrigamiError.storage("génération d'une clé RSA impossible")
        }
        // PrivateKeyInfo ::= SEQUENCE { version 0, AlgorithmIdentifier rsaEncryption, OCTET STRING RSAPrivateKey }
        let der = ASN1.sequence(ASN1.integerZero + rsaAlgorithm + ASN1.tagged(0x04, pkcs1))
        return pem(der, label: "PRIVATE KEY")
    }

    /// Clé publique (PEM SPKI) d'une clé privée PEM PKCS#8 produite par `rsaPrivatePEM`.
    static func rsaPublicPEM(fromPrivate privatePEM: String) throws -> String {
        let body = privatePEM.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body), der.count > 26 else { throw OrigamiError.storage("clé privée RSA illisible") }
        // En-tête PKCS#8 de longueur fixe pour une clé 2048 bits : on retrouve l'OCTET STRING final.
        guard let pkcs1 = ASN1.lastOctetString(in: der) else { throw OrigamiError.storage("clé privée RSA illisible") }
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(key),
              let publicPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw OrigamiError.storage("clé publique RSA impossible à dériver")
        }
        // SubjectPublicKeyInfo ::= SEQUENCE { AlgorithmIdentifier, BIT STRING RSAPublicKey }
        let der2 = ASN1.sequence(rsaAlgorithm + ASN1.tagged(0x03, Data([0]) + publicPKCS1))
        return pem(der2, label: "PUBLIC KEY")
    }

    /// AlgorithmIdentifier { rsaEncryption (1.2.840.113549.1.1.1), NULL }.
    static let rsaAlgorithm = ASN1.sequence(Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]))

    static func pem(_ der: Data, label: String) -> String {
        let base64 = der.base64EncodedString()
        var lines: [String] = []
        var index = base64.startIndex
        while index < base64.endIndex {
            let end = base64.index(index, offsetBy: 64, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<end]))
            index = end
        }
        return "-----BEGIN \(label)-----\n" + lines.joined(separator: "\n") + "\n-----END \(label)-----\n"
    }

    // MARK: Ed25519

    static func ed25519JWK() -> String {
        let key = Curve25519.Signing.PrivateKey()
        let fields: [(String, String)] = [
            ("alg", "EdDSA"), ("crv", "Ed25519"), ("d", base64URL(key.rawRepresentation)),
            ("kid", UUID().uuidString.lowercased()), ("kty", "OKP"), ("use", "sig"),
            ("x", base64URL(key.publicKey.rawRepresentation)),
        ]
        return "{" + fields.map { "\"\($0.0)\":\"\($0.1)\"" }.joined(separator: ",") + "}"
    }
}

/// Encodage DER minimal, pour envelopper les clés RSA.
enum ASN1 {
    static let integerZero = Data([0x02, 0x01, 0x00])

    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func tagged(_ tag: UInt8, _ content: Data) -> Data { Data([tag]) + length(content.count) + content }
    static func sequence(_ content: Data) -> Data { tagged(0x30, content) }

    /// Contenu du dernier élément de premier niveau d'une SEQUENCE, s'il est une OCTET STRING.
    static func lastOctetString(in der: Data) -> Data? {
        let bytes = [UInt8](der)
        func header(at index: Int) -> (tag: UInt8, start: Int, length: Int)? {
            guard index + 1 < bytes.count else { return nil }
            let first = bytes[index + 1]
            if first < 0x80 { return (bytes[index], index + 2, Int(first)) }
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, index + 1 + count < bytes.count else { return nil }
            let length = bytes[(index + 2)...(index + 1 + count)].reduce(0) { $0 << 8 | Int($1) }
            return (bytes[index], index + 2 + count, length)
        }
        guard let outer = header(at: 0), outer.tag == 0x30 else { return nil }
        var index = outer.start
        var last: (tag: UInt8, start: Int, length: Int)?
        while index < min(outer.start + outer.length, bytes.count), let element = header(at: index) {
            last = element
            index = element.start + element.length
        }
        guard let last, last.tag == 0x04, last.start + last.length <= bytes.count else { return nil }
        return Data(bytes[last.start..<(last.start + last.length)])
    }
}

/// Coffre d'un bac à sable : superposé au trousseau, il n'écrit jamais dedans.
///
/// Ordre de lecture d'un secret :
/// 1. la valeur reprise d'un fichier `.env` (`--secrets-from`), par le nom canonique du secret ;
/// 2. le trousseau du projet ;
/// 3. avec `--dev-secrets`, une valeur générée (`DevSecrets`), propre au bac à sable.
///
/// Avec `--dev-secrets`, seuls les secrets **absents** sont générés : ceux du trousseau sont gardés
/// (un accès refusé au trousseau est alors traité comme un trousseau vide : tout est généré).
/// Les valeurs propres au bac à sable (reprises ou générées, jamais celles du trousseau) sont
/// conservées par `SandboxVault` pour `sandbox exec`/`http`, puis détruites avec le bac à sable.
public final class SandboxSecretStore: SecretStore, @unchecked Sendable {
    public enum Origin: String, Sendable, Codable { case keychain, imported, generated }

    private let base: SecretStore
    private let imported: [String: String]
    private let generate: Bool
    private let lock = NSLock()
    private var generated: [String: String] = [:]
    private var served: [String: Origin] = [:]
    public let imageScope = UUID().uuidString

    /// - Parameter imported: secret → valeur reprise d'un fichier `.env` (voir `SecretImport`).
    public init(base: SecretStore, imported: [String: String] = [:], generate: Bool) {
        self.base = base
        self.imported = imported
        self.generate = generate
    }

    /// Valeurs propres au bac à sable (reprises ou générées) : jamais celles du trousseau.
    public var own: [String: String] {
        lock.withLock {
            served.filter { $0.value != .keychain }.reduce(into: [:]) { result, entry in
                result[entry.key] = imported[entry.key] ?? generated[entry.key]
            }
        }
    }

    /// Provenance de chaque secret servi (noms seulement, jamais de valeur).
    public var origins: [String: Origin] { lock.withLock { served } }

    public func value(project: String, name: String) throws -> String? {
        if let value = imported[name] {
            lock.withLock { served[name] = .imported }
            return value
        }
        do {
            if let value = try base.value(project: project, name: name) {
                lock.withLock { served[name] = .keychain }
                return value
            }
        } catch let denied as SecretAccessDenied {
            if !generate { throw denied }
        }
        guard generate else { return nil }
        return try lock.withLock {
            if let value = generated[name] {
                served[name] = .generated
                return value
            }
            var companion: String?
            if let counterpart = DevSecrets.privateCounterpart(of: name) {
                if generated[counterpart] == nil, imported[counterpart] == nil {
                    generated[counterpart] = try DevSecrets.generate(counterpart)
                }
                companion = imported[counterpart] ?? generated[counterpart]
            }
            let value = try DevSecrets.generate(name, companion: companion)
            generated[name] = value
            served[name] = .generated
            return value
        }
    }

    /// Jamais d'écriture : ni dans le trousseau, ni ailleurs.
    public func store(_ value: String, project: String, name: String) throws {
        throw OrigamiError.storage("un bac à sable n'enregistre pas de secret")
    }

    public func checkAccess(project: String) throws {
        if generate { return }
        try base.checkAccess(project: project)
    }
}

/// Valeurs propres à un bac à sable (reprises ou générées), dans
/// `~/.origami/run/sandboxes/<id>/secrets.json` (dossier 700, fichier 600) : `sandbox exec` et
/// `sandbox http` les retrouvent pour les en-têtes et l'expurgation. Supprimé avec le bac à sable.
/// Les valeurs du trousseau n'y sont jamais écrites.
public struct SandboxVault: Sendable {
    public let root: String

    public static var defaultRoot: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".origami/run/sandboxes").path
    }

    public init(root: String = SandboxVault.defaultRoot) {
        self.root = root
    }

    func directory(_ id: String) -> String { (root as NSString).appendingPathComponent(id) }
    func file(_ id: String) -> String { (directory(id) as NSString).appendingPathComponent("secrets.json") }

    public func write(_ values: [String: String], for id: String) throws {
        guard UUID(uuidString: id) != nil else { return }
        let manager = FileManager.default
        try manager.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(atPath: directory(id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(values)
        let path = file(id)
        // Créé d'emblée en 600 : la valeur n'est jamais lisible par un autre compte, même un instant.
        guard manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: path) else {
            throw OrigamiError.storage("écriture des secrets du bac à sable impossible")
        }
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
    }

    /// État d'un bac à sable, pour le mettre à jour sans le recréer (voir `Sandboxes.update`).
    public func writeState(_ state: SandboxState, for id: String) throws {
        guard UUID(uuidString: id) != nil else { return }
        try FileManager.default.createDirectory(atPath: directory(id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = (directory(id) as NSString).appendingPathComponent("state.json")
        try JSONEncoder().encode(state).write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o600)
    }

    public func state(_ id: String) -> SandboxState? {
        guard UUID(uuidString: id) != nil,
              let data = FileManager.default.contents(atPath: (directory(id) as NSString).appendingPathComponent("state.json")) else { return nil }
        return try? JSONDecoder().decode(SandboxState.self, from: data)
    }

    public func read(_ id: String) -> [String: String] {
        guard UUID(uuidString: id) != nil, let data = FileManager.default.contents(atPath: file(id)) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    public func remove(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        try? FileManager.default.removeItem(atPath: directory(id))
    }
}

/// Ce qu'il faut pour mettre à jour un bac à sable en marche : sa configuration complète (référence,
/// services ajoutés), ses options, sa branche interne et les ports du Mac déjà attribués (les URL
/// données à l'agent restent valables).
public struct SandboxState: Codable, Sendable, Equatable {
    public var pattern: CreasePattern
    public var only: [String]
    public var isolated: Bool
    public var devSecrets: Bool
    public var flap: UUID
    /// Port d'origine → port du Mac attribué au bac à sable.
    public var ports: [Int: Int]

    public init(pattern: CreasePattern, only: [String], isolated: Bool, devSecrets: Bool, flap: UUID, ports: [Int: Int]) {
        self.pattern = pattern
        self.only = only
        self.isolated = isolated
        self.devSecrets = devSecrets
        self.flap = flap
        self.ports = ports
    }
}
