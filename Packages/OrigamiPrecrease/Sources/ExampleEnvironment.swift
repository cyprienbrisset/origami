import Foundation
import OrigamiCore

/// Variables d'un fichier d'exemple (`.env.example`…) reprises pour un service construit sans
/// Compose : adresses de bases reliées aux services standard, variables d'hôte (`DB_HOST`) et
/// leurs voisines (`DB_PASSWORD`), secrets remplacés par des références, le reste recopié.
enum ExampleEnvironment {
    static let names = [".env.example", ".env.sample", ".env.dist", ".env.template", ".env"]

    /// Fichier d'exemple le plus proche : dossier du service, puis ses parents jusqu'à la racine.
    static func nearest(in stock: PaperStock, from folder: String, names: [String] = names) throws -> (file: String, values: Dotenv)? {
        var directory = folder
        while true {
            for name in names {
                let candidate = directory.joined(name)
                if let content = try stock.read(candidate) {
                    return (candidate, Dotenv(parsing: String(decoding: content, as: UTF8.self)))
                }
            }
            if directory == "." { return nil }
            directory = directory.folder
        }
    }

    /// Remplit l'environnement de `blank` ; renvoie les valeurs lues (nil : aucun fichier).
    @discardableResult
    static func apply(stock: PaperStock, folder: String, into blank: inout Blank, ledger: SecretLedger,
                      preferred: Set<Kit>, report: inout PrecreaseReport) throws -> Dotenv? {
        guard let example = try nearest(in: stock, from: folder) else { return nil }
        let values = example.values
        // Variables d'hôte d'abord : leurs voisines (port, utilisateur, mot de passe, base) les suivent.
        var prefixes: [(prefix: String, kit: Kit)] = []
        for (key, _) in values.entries {
            if let kit = Kit.wantedHost(key: key, values: values, preferred: preferred) {
                blank.hostLinks[key] = kit
                prefixes.append((String(key.dropLast("HOST".count)), kit))
            }
        }
        for (key, value) in values.entries where blank.hostLinks[key] == nil {
            let usage = "\(blank.name).env.\(key)"
            if let host = prefixes.first(where: { key.hasPrefix($0.prefix) }),
               let role = Kit.Credential(suffix: String(key.dropFirst(host.prefix.count))) {
                blank.credentialLinks[key] = Blank.CredentialLink(kit: host.kit, role: role)
                // Le mot de passe d'exemple n'est pas repris, mais une recopie ailleurs doit rester masquée.
                if role == .password { ledger.witness(variable: key, value: value) }
            } else if let kit = Kit.wanted(key: key, value: value, preferred: preferred) {
                blank.links[key] = kit
                blank.linkExamples[key] = value
            } else if Watermark.isSecret(key, value: value) {
                blank.env[key] = "secret:\(ledger.register(variable: key, value: value, owner: blank.name, usage: usage))"
            } else {
                blank.env[key] = ledger.scrub(value, variable: key, owner: blank.name, usage: usage)
            }
        }
        blank.exampleFile = example.file
        report.inferred.append("\(stock.name)/\(example.file) : variables reprises pour \(blank.name)")
        return values
    }

    /// Complète l'environnement d'un service de Compose construit depuis un dépôt : les variables du
    /// fichier d'exemple de ce dépôt que le Compose ne définit pas (un Compose local en retard sur le
    /// code : le service refuserait de démarrer sans elles). Le Compose garde toujours la main ; une
    /// valeur sensible devient une référence de secret, l'adresse d'une base est reliée au service du
    /// projet, une autre adresse locale (`localhost`) n'est pas reprise. Renvoie les variables ajoutées.
    @discardableResult
    static func complete(stock: PaperStock, folder: String, into blank: inout Blank, ledger: SecretLedger,
                         report: inout PrecreaseReport) throws -> [String] {
        // Fichiers d'exemple seulement : un `.env` réel sert à l'interpolation du Compose, pas aux conteneurs.
        guard let example = try nearest(in: stock, from: folder, names: names.filter { $0 != ".env" }) else { return [] }
        let defined = Set(blank.env.keys).union(blank.links.keys).union(blank.hostLinks.keys).union(blank.credentialLinks.keys)
        var added: [String] = []
        for (key, value) in example.values.entries where !defined.contains(key) {
            // Adresse d'une base ou d'un cache (`VALKEY_URL=redis://localhost:6379`) : reliée au service
            // du projet, comme pour un dépôt sans Compose ; une autre adresse locale n'est pas reprise.
            if let kit = Kit.wanted(key: key, value: value, preferred: []) {
                blank.links[key] = kit
                blank.linkExamples[key] = value
                added.append(key)
                continue
            }
            let lower = value.lowercased()
            guard !lower.contains("localhost"), !lower.contains("127.0.0.1") else { continue }
            let usage = "\(blank.name).env.\(key)"
            if Watermark.isSecret(key, value: value) {
                blank.env[key] = "secret:\(ledger.register(variable: key, value: value, owner: blank.name, usage: usage))"
            } else {
                blank.env[key] = ledger.scrub(value, variable: key, owner: blank.name, usage: usage)
            }
            added.append(key)
        }
        if !added.isEmpty {
            report.inferred.append("\(stock.name)/\(example.file) : \(added.count) variable(s) absente(s) du Compose reprise(s) pour \(blank.name)")
        }
        return added
    }

    /// Services annoncés par les dépendances (`pg`, `ioredis`…) sans variable d'adresse dans
    /// l'exemple : une variable conventionnelle (`DATABASE_URL`, `REDIS_URL`) est proposée.
    static func linkDependencies(_ fiber: Fiber, into blank: inout Blank, report: inout PrecreaseReport) {
        let covered = Set(blank.links.values).union(blank.hostLinks.values)
        // Deux bases SQL annoncées : une seule DATABASE_URL, pour la première trouvée.
        var usedVariables = Set(blank.links.keys).union(blank.env.keys)
        for kit in fiber.kits.keys.sorted() where !covered.contains(kit) {
            let variable = kit.variable
            guard !usedVariables.contains(variable) else { continue }
            usedVariables.insert(variable)
            blank.links[variable] = kit
            report.inferred.append("\(blank.name) : \(variable) proposée pour \(kit.label) (\(fiber.kits[kit] ?? "dépendance"))")
        }
    }
}
