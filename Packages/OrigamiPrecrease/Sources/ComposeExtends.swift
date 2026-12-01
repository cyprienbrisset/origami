import Foundation
import OrigamiCore

/// Résolution de `services.<x>.extends`, comme Compose : le service hérite de la définition du
/// service de base (même fichier, ou `file:` d'un autre fichier du dépôt), fusionnée selon les
/// règles de `ComposeMerge.service` — la définition locale l'emporte. `depends_on` et
/// `volumes_from` du service de base ne sont pas hérités. Les chemins relatifs du service de base
/// (`build`, `env_file`, montages) restent relatifs au fichier qui le déclare. Les cycles et les
/// fichiers hors du dépôt sont refusés et signalés dans le rapport.
struct ComposeExtends {
    struct Refusal: Error { let reason: String }

    /// Profondeur maximale d'une chaîne d'extensions (au-delà : refus, comme un cycle).
    static let maxDepth = 16

    let stock: PaperStock
    /// Fichier principal, relatif à la racine du dépôt.
    let file: String
    /// Services de chaque fichier lu (le fichier principal, override fusionné, puis ceux de `file:`).
    private var documents: [String: [String: JSONValue]]

    init(stock: PaperStock, file: String, services: [String: JSONValue]) {
        self.stock = stock
        self.file = file
        documents = [file: services]
    }

    /// Services du fichier principal, extensions résolues. Une extension refusée est retirée
    /// (le service garde sa propre définition) et signalée par `ignore`.
    mutating func resolve(ignore: (String, String) -> Void) -> [String: JSONValue] {
        var result = documents[file] ?? [:]
        for (name, value) in result.sorted(by: { $0.key < $1.key }) {
            guard var definition = value.objectValue, definition["extends"] != nil else { continue }
            do {
                result[name] = .object(try expand(name, in: file, chain: []))
            } catch {
                definition.removeValue(forKey: "extends")
                result[name] = .object(definition)
                ignore("services.\(name).extends", (error as? Refusal)?.reason ?? error.localizedDescription)
            }
        }
        return result
    }

    /// Définition complète du service `name` de `file`, ses chemins relatifs exprimés depuis le
    /// dossier de `file`.
    private mutating func expand(_ name: String, in file: String, chain: [String]) throws -> [String: JSONValue] {
        let step = file == self.file ? name : "\(file) : \(name)"
        guard !chain.contains(step) else {
            throw Refusal(reason: "cycle d'extension refusé : \((chain + [step]).map(ComposeReader.printable).joined(separator: " → "))")
        }
        guard chain.count < Self.maxDepth else {
            throw Refusal(reason: "chaîne d'extension de plus de \(Self.maxDepth) niveaux refusée")
        }
        guard var definition = try services(of: file)[name]?.objectValue else {
            throw Refusal(reason: "service de base « \(ComposeReader.printable(name)) » introuvable dans \(stock.name)/\(file)")
        }
        guard let extends = definition.removeValue(forKey: "extends") else { return definition }

        let baseName: String
        var baseFile = file
        if let service = extends.stringValue {
            baseName = service
        } else if let object = extends.objectValue, let service = object["service"]?.stringValue {
            baseName = service
            if let other = object["file"]?.stringValue {
                // Mêmes garde-fous que les montages : chemin réel, confiné au dépôt.
                guard let resolved = stock.normalize(other, from: file.folder), stock.contains(stock.realPath(resolved)) else {
                    throw Refusal(reason: "fichier hors du dépôt refusé : \(ComposeReader.printable(other))")
                }
                baseFile = resolved
            }
        } else {
            throw Refusal(reason: "forme d'extends illisible (attendu : service, et file facultatif)")
        }

        var base = try expand(baseName, in: baseFile, chain: chain + [step])
        // Jamais hérités, comme dans Compose.
        base.removeValue(forKey: "depends_on")
        base.removeValue(forKey: "volumes_from")
        if baseFile.folder != file.folder { base = Self.rebase(base, from: baseFile.folder, to: file.folder) }
        return ComposeMerge.service(base, definition)
    }

    private mutating func services(of file: String) throws -> [String: JSONValue] {
        if let known = documents[file] { return known }
        guard let data = try stock.read(file) else {
            throw Refusal(reason: "fichier introuvable : \(stock.name)/\(ComposeReader.printable(file))")
        }
        let root: JSONValue
        do {
            root = try FoldingPaper.load(data)
        } catch {
            throw Refusal(reason: "\(stock.name)/\(file) illisible : \(error.localizedDescription)")
        }
        guard let document = root.objectValue else {
            throw Refusal(reason: "\(stock.name)/\(file) : le document n'est pas un objet")
        }
        let services = document["services"]?.objectValue ?? [:]
        documents[file] = services
        return services
    }

    // MARK: Chemins relatifs

    /// Réexprime les chemins relatifs d'une définition (écrits depuis `origin`) depuis `destination`.
    /// La validation (sortie du dépôt, liens symboliques) reste faite par le lecteur, sur le résultat.
    static func rebase(_ definition: [String: JSONValue], from origin: String, to destination: String) -> [String: JSONValue] {
        func move(_ path: String) -> String { rebase(path, from: origin, to: destination) }
        var result = definition
        if let build = definition["build"] {
            if let context = build.stringValue {
                if !isRemote(context) { result["build"] = .string(move(context)) }
            } else if var object = build.objectValue {
                let context = object["context"]?.stringValue ?? "."
                if !isRemote(context) { object["context"] = .string(move(context)) }
                result["build"] = .object(object)
            }
        }
        if let envFile = definition["env_file"] {
            func moved(_ entry: JSONValue) -> JSONValue {
                if let path = entry.stringValue { return .string(move(path)) }
                if var object = entry.objectValue, let path = object["path"]?.stringValue {
                    object["path"] = .string(move(path))
                    return .object(object)
                }
                return entry
            }
            result["env_file"] = envFile.arrayValue.map { .array($0.map(moved)) } ?? moved(envFile)
        }
        if let volumes = definition["volumes"]?.arrayValue {
            result["volumes"] = .array(volumes.map { entry in
                if let text = entry.stringValue {
                    var parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                    guard parts.count > 1, parts[0].hasPrefix(".") else { return entry }
                    parts[0] = move(parts[0])
                    return .string(parts.joined(separator: ":"))
                }
                guard var object = entry.objectValue, let source = object["source"]?.stringValue else { return entry }
                let isBind = object["type"]?.stringValue == "bind"
                guard source.hasPrefix(".") || isBind && !source.hasPrefix("/") && !source.hasPrefix("~") else { return entry }
                object["source"] = .string(move(source))
                return .object(object)
            })
        }
        return result
    }

    /// Chemin `path`, relatif à `origin`, réécrit relativement à `destination` (tous deux relatifs à
    /// la racine). Calcul purement lexical ; le résultat commence toujours par `.`.
    static func rebase(_ path: String, from origin: String, to destination: String) -> String {
        var parts: [Substring] = origin == "." ? [] : origin.split(separator: "/")
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                if let last = parts.last, last != ".." { parts.removeLast() } else { parts.append("..") }
            default: parts.append(component)
            }
        }
        let up = destination == "." ? [] : Array(repeating: Substring(".."), count: destination.split(separator: "/").count)
        let joined = (up + parts).joined(separator: "/")
        if joined.isEmpty { return "." }
        return joined.hasPrefix(".") ? joined : "./" + joined
    }

    private static func isRemote(_ context: String) -> Bool {
        context.contains("://") || context.hasPrefix("git@")
    }
}
