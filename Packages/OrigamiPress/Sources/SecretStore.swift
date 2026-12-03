import Foundation
import OrigamiCore
import Security

/// Coffre des valeurs secrètes référencées par les patrons (`secret:<nom>`).
/// Les valeurs ne sont jamais écrites dans l'historique : seulement dans le Keychain.
public protocol SecretStore: Sendable {
    func value(project: String, name: String) throws -> String?
    func store(_ value: String, project: String, name: String) throws
    /// Lève `SecretAccessDenied` si les secrets du projet existent mais sont refusés à ce programme
    /// (à distinguer de secrets simplement absents).
    func checkAccess(project: String) throws
    /// Portée des images construites avec ces secrets en argument de build : vide pour le trousseau,
    /// propre à chaque coffre de bac à sable (une image qui a reçu un secret n'est jamais partagée entre les deux).
    var imageScope: String { get }
}

extension SecretStore {
    public func checkAccess(project: String) throws {}
    public var imageScope: String { "" }
}

/// Le trousseau refuse les secrets d'un projet à ce programme : ils existent, mais ce programme
/// n'est pas autorisé à les lire (autre version de la commande, accès refusé dans la fenêtre du trousseau).
public struct SecretAccessDenied: Error, LocalizedError, Equatable {
    public let project: String
    public let status: Int32
    public let program: String

    public var errorDescription: String? {
        "Le trousseau refuse l'accès aux secrets de « \(project) » à ce programme (\(program), code \(status)). "
            + "Ils ne sont pas vides : utilisez la commande origami de l'app (menu Origami › Installer la commande origami…), "
            + "ou autorisez ce programme quand le trousseau le demande."
    }
}

/// Coffre adossé au Keychain de l'utilisateur : un seul élément par projet (mot de passe générique,
/// service `dev.origami.vault`, compte `<projet>`), qui contient tous ses secrets.
///
/// macOS demande l'autorisation d'accès par élément et par programme. Un élément par secret, c'était
/// une fenêtre par secret, et à chaque démarrage : l'app devenait inutilisable sur un projet à
/// quarante secrets. Désormais :
/// - un seul élément par projet, lu une fois par processus puis gardé en mémoire ;
/// - à sa création, l'élément autorise d'emblée l'app Origami et sa commande `origami` intégrée,
///   en plus du programme qui l'écrit : ni l'une ni l'autre n'a de fenêtre à afficher.
/// Les éléments de l'ancien format (service `dev.origami.secrets.<projet>`, un par secret) sont
/// encore lus, puis recopiés dans le coffre du projet.
public struct KeychainSecretStore: SecretStore {
    public init() {}

    static let vaultService = "dev.origami.vault"

    public func value(project: String, name: String) throws -> String? {
        if let value = try VaultCache.shared.vault(project)[name] { return value }
        // Absent du coffre gardé en mémoire : peut-être ajouté depuis par la CLI ou l'app, on relit.
        if let value = try VaultCache.shared.vault(project, refresh: true)[name] { return value }
        // Ancien format : lu une fois, puis recopié dans le coffre du projet.
        guard let legacy = try Self.legacyValue(project: project, name: name) else { return nil }
        try? store(legacy, project: project, name: name)
        return legacy
    }

    public func checkAccess(project: String) throws {
        _ = try VaultCache.shared.vault(project)
    }

    public func store(_ value: String, project: String, name: String) throws {
        var vault = try VaultCache.shared.vault(project)
        vault[name] = value
        try Self.write(vault, project: project)
        VaultCache.shared.set(vault, for: project)
    }

    // MARK: Keychain

    static func read(project: String) throws -> [String: String] {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: vaultService,
            kSecAttrAccount as String: project,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        // Accès refusé (fenêtre refusée, autorisation impossible sans interface, programme non autorisé).
        if [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled, errSecNoAccessForItem].contains(status) {
            throw SecretAccessDenied(project: project, status: status,
                                     program: signedPath(of: nil)?.path ?? (CommandLine.arguments.first ?? "?"))
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw OrigamiError.storage("lecture des secrets de « \(project) » dans le Keychain impossible (\(status))")
        }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func write(_ vault: [String: String], project: String) throws {
        let data = try JSONEncoder().encode(vault)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: vaultService,
            kSecAttrAccount as String: project,
        ]
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Origami — secrets de \(project)"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            if let access = trustedAccess(label: "Origami — secrets de \(project)") { item[kSecAttrAccess as String] = access }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw OrigamiError.storage("enregistrement des secrets de « \(project) » dans le Keychain impossible (\(status))")
        }
    }

    /// Programmes autorisés d'emblée : celui qui écrit, l'app Origami et sa commande intégrée
    /// (`Contents/MacOS/Origami`, `Contents/Helpers/origami`), retrouvés depuis le programme courant.
    static func trustedAccess(label: String) -> SecAccess? {
        var trusted: [SecTrustedApplication] = []
        for path in trustedPaths() {
            var application: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(path, &application) == errSecSuccess, let application {
                trusted.append(application)
            }
        }
        var access: SecAccess?
        guard SecAccessCreate(label as CFString, trusted as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }

    /// Chemins autorisés. Le programme courant est identifié par sa signature de code, jamais par
    /// `argv[0]` (que celui qui lance le programme choisit) ; ses voisins du même paquet d'app ne sont
    /// retenus que si leur signature est valide.
    static func trustedPaths() -> [String] {
        guard let current = signedPath(of: nil) else { return [] }
        var paths = [current.path]
        // Dans l'app (Contents/MacOS ou Contents/Helpers) : les deux programmes du paquet.
        let contents = current.deletingLastPathComponent().deletingLastPathComponent()
        if contents.lastPathComponent == "Contents" {
            for sibling in ["MacOS/Origami", "Helpers/origami"] {
                let url = contents.appendingPathComponent(sibling)
                if url.path != current.path, signedPath(of: url) != nil { paths.append(url.path) }
            }
        }
        return paths
    }

    /// Chemin d'un programme dont la signature de code est valide (nil : le programme courant).
    static func signedPath(of url: URL?) -> URL? {
        var staticCode: SecStaticCode?
        if let url {
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess else { return nil }
        } else {
            var code: SecCode?
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
                  SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess else { return nil }
        }
        guard let staticCode, SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess else { return nil }
        var path: CFURL?
        guard SecCodeCopyPath(staticCode, [], &path) == errSecSuccess, let path else { return nil }
        return (path as URL).resolvingSymlinksInPath()
    }

    static func legacyValue(project: String, name: String) throws -> String? {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.origami.secrets.\(project)",
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw OrigamiError.storage("lecture du secret « \(name) » dans le Keychain impossible (\(status))")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Coffres déjà lus par ce processus : le Keychain n'est interrogé qu'une fois par projet.
final class VaultCache: @unchecked Sendable {
    static let shared = VaultCache()
    private let lock = NSLock()
    private var vaults: [String: [String: String]] = [:]

    func vault(_ project: String, refresh: Bool = false) throws -> [String: String] {
        if !refresh, let cached = lock.withLock({ vaults[project] }) { return cached }
        let vault = try KeychainSecretStore.read(project: project)
        lock.withLock { vaults[project] = vault }
        return vault
    }

    func set(_ vault: [String: String], for project: String) {
        lock.withLock { vaults[project] = vault }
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
