import Foundation
import OrigamiCore
import Security

/// Coffre des valeurs secrètes référencées par les patrons (`secret:<nom>`).
/// Les valeurs ne sont jamais écrites dans l'historique : seulement dans le Keychain.
public protocol SecretStore: Sendable {
    func value(project: String, name: String) throws -> String?
    func store(_ value: String, project: String, name: String) throws
}

/// Coffre adossé au Keychain de l'utilisateur (mots de passe génériques,
/// service `dev.origami.secrets.<projet>`, compte `<nom du secret>`).
public struct KeychainSecretStore: SecretStore {
    public init() {}

    private func query(project: String, name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.origami.secrets.\(project)",
            kSecAttrAccount as String: name,
        ]
    }

    public func value(project: String, name: String) throws -> String? {
        var request = query(project: project, name: name)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw OrigamiError.storage("lecture du secret « \(name) » dans le Keychain impossible (\(status))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func store(_ value: String, project: String, name: String) throws {
        let data = Data(value.utf8)
        let base = query(project: project, name: name)
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrLabel as String] = "Origami — \(project) — \(name)"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw OrigamiError.storage("enregistrement du secret « \(name) » dans le Keychain impossible (\(status))")
        }
    }
}

/// Coffre en mémoire, pour les tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func value(project: String, name: String) throws -> String? {
        lock.withLock { values["\(project)/\(name)"] }
    }

    public func store(_ value: String, project: String, name: String) throws {
        lock.withLock { values["\(project)/\(name)"] = value }
    }
}
