import Foundation
import OrigamiCore

/// Lecteur de Dockerfile, pour les dépôts sans fichier Compose : un service par Dockerfile,
/// ports tirés d'`EXPOSE`, bases de données déduites des variables d'exemple (`DATABASE_URL`…)
/// et des dépendances de l'application (`pg`, `redis`…) quand ses manifestes sont lisibles.
struct DockerfileReader {
    let stock: PaperStock
    /// Dockerfile relatif à la racine du dépôt.
    let file: String
    let ledger: SecretLedger
    /// Nom du service (`api` pour `api.Dockerfile`) ; nil : le dossier, ou le dépôt à la racine.
    var name: String?
    /// Pile lue dans les manifestes du même dossier, si elle existe (dépendances, preuves).
    var fiber: Fiber?

    init(stock: PaperStock, file: String, ledger: SecretLedger, name: String? = nil, fiber: Fiber? = nil) {
        self.stock = stock
        self.file = file
        self.ledger = ledger
        self.name = name
        self.fiber = fiber
    }

    /// Instructions du Dockerfile (continuations `\` jointes, commentaires retirés).
    static func instructions(_ text: String) -> [(keyword: String, arguments: String)] {
        var result: [(String, String)] = []
        var pending = ""
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasSuffix("\\") {
                pending += line.dropLast() + " "
                continue
            }
            let full = (pending + line).trimmingCharacters(in: .whitespaces)
            pending = ""
            guard !full.isEmpty else { continue }
            let keyword = full.prefix { !$0.isWhitespace }
            result.append((keyword.uppercased(), full.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)))
        }
        return result
    }

    /// Ports d'`EXPOSE` (`8080`, `8080/tcp`, `${PORT:-3000}` avec valeur par défaut d'un `ARG`/`ENV`).
    static func exposedPorts(_ text: String) -> [String] {
        var defaults: [String: String] = [:]
        var ports: [String] = []
        for (keyword, arguments) in instructions(text) {
            switch keyword {
            case "ARG", "ENV":
                for word in ShellWords.split(arguments) {
                    if let equal = word.firstIndex(of: "=") { defaults[String(word[..<equal])] = String(word[word.index(after: equal)...]) }
                }
                if keyword == "ENV", !arguments.contains("="), case let words = ShellWords.split(arguments), words.count == 2 {
                    defaults[words[0]] = words[1]
                }
            case "EXPOSE":
                for word in ShellWords.split(arguments) {
                    let value = Interpolator(values: Dotenv(entries: defaults.map { ($0.key, $0.value) }), secretName: { _ in nil }).interpolate(word).text
                    var proto = "tcp"
                    var port = value
                    if let slash = value.firstIndex(of: "/") {
                        port = String(value[..<slash])
                        proto = String(value[value.index(after: slash)...]).lowercased()
                    }
                    if let number = Int(port), (1...65535).contains(number), ["tcp", "udp"].contains(proto) {
                        ports.append("\(number)/\(proto)")
                    }
                }
            default:
                continue
            }
        }
        return Array(NSOrderedSet(array: ports)) as? [String] ?? ports
    }

    /// Chemins copiés depuis le contexte (`COPY`/`ADD`, hors `--from` et adresses), sans `./` ni joker.
    static func copiedSources(_ text: String) -> [String] {
        instructions(text).flatMap { keyword, arguments -> [String] in
            guard keyword == "COPY" || keyword == "ADD", !arguments.contains("--from") else { return [] }
            let words = ShellWords.split(arguments).filter { !$0.hasPrefix("--") }
            return words.dropLast().compactMap { word in
                var path = word
                while path.hasPrefix("./") { path.removeFirst(2) }
                while path.hasSuffix("/") { path.removeLast() }
                guard !path.isEmpty, path != ".", !path.contains("*"), !path.contains("://"), !path.contains("$") else { return nil }
                return path
            }
        }
    }

    /// Le Dockerfile copie-t-il tout le code avant d'installer les dépendances Node ? Chaque branche
    /// réinstalle alors toutes ses dépendances, et deux branches ne partagent aucune de ces couches.
    static func installsAfterFullCopy(_ text: String) -> Bool {
        let manifests = ["package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]
        let install = #"(^|[\s;&|(])(npm\s+(ci|install|i)\b|pnpm\s+(install|i)\b|yarn(\s+install\b|\s*($|&|;))|bun\s+install\b)"#
        var copiedAll = false
        var copiedManifests = false
        for (keyword, arguments) in instructions(text) {
            switch keyword {
            case "FROM":
                copiedAll = false
                copiedManifests = false
            case "COPY", "ADD":
                let sources = ShellWords.split(arguments).filter { !$0.hasPrefix("--") }.dropLast()
                if sources.contains(where: { $0 == "." || $0 == "./" }) {
                    copiedAll = true
                } else if sources.contains(where: { source in
                    source.contains(".origami/pulp") || manifests.contains { source.hasSuffix($0) } || source.hasPrefix("package")
                }) {
                    copiedManifests = true
                }
            case "RUN":
                if copiedAll, !copiedManifests, arguments.range(of: install, options: .regularExpression) != nil { return true }
            default:
                continue
            }
        }
        return false
    }

    func read(into report: inout PrecreaseReport) throws -> Blank? {
        guard let data = try stock.read(file) else { return nil }
        if Self.installsAfterFullCopy(String(decoding: data, as: UTF8.self)) {
            report.warnings.append("\(stock.name)/\(file) : tout le code est copié avant l'installation des dépendances, "
                + "chaque branche les réinstalle en entier et n'en partage rien. Copiez d'abord package.json et le verrou, "
                + "installez, puis copiez le code (ou utilisez la couche commune d'Origami : COPY .origami/pulp/base/).")
        }
        let folder = file.folder
        let base = name ?? (folder == "." ? stock.name : (folder as NSString).lastPathComponent)
        var blank = Blank(name: base, repository: stock.name, source: file, scope: "\(stock.name):\(file)", folder: folder)
        blank.build = Blank.Build(context: folder, dockerfile: (file as NSString).lastPathComponent)
        // Un Dockerfile rangé dans un sous-dossier (`.storybook/Dockerfile`) qui copie des fichiers de la
        // racine du dépôt se construit depuis la racine, comme le fait son `docker build -f`.
        if folder != ".", Self.copiedSources(String(decoding: data, as: UTF8.self)).contains(where: { source in
            !stock.exists(folder.joined(source)) && stock.exists(source)
        }) {
            blank.build = Blank.Build(context: ".", dockerfile: file)
            report.inferred.append("\(stock.name)/\(file) : construit depuis la racine du dépôt (il y copie des fichiers)")
        }
        blank.fiber = fiber
        blank.rewritesLocalhost = true

        let exposed = Self.exposedPorts(String(decoding: data, as: UTF8.self))
        blank.ports = exposed.map { port in
            let parts = port.split(separator: "/")
            return "\(parts[0]):\(parts[0])/\(parts[1])"
        }

        let values = try ExampleEnvironment.apply(stock: stock, folder: folder, into: &blank, ledger: ledger,
                                                  preferred: Set(fiber.map { Array($0.kits.keys) } ?? []), report: &report)
        // Sans EXPOSE, une variable PORT donne le port du service, à défaut celui du framework.
        if blank.ports.isEmpty, let port = values?["PORT"].flatMap(Int.init), (1...65535).contains(port) {
            blank.ports = ["\(port):\(port)/tcp"]
            report.inferred.append("\(blank.name) : port \(port) déduit de PORT")
        } else if blank.ports.isEmpty, let fiber, let port = fiber.port {
            blank.ports = ["\(port):\(port)/tcp"]
            report.inferred.append("\(blank.name) : port \(port) déduit de \(fiber.framework ?? fiber.language.rawValue)")
        }
        if let fiber { ExampleEnvironment.linkDependencies(fiber, into: &blank, report: &report) }
        return blank
    }
}

/// Noms de Dockerfile reconnus : `Dockerfile`, ses variantes (`Dockerfile.dev`, `Dockerfile.prod`)
/// et les Dockerfile nommés (`api.Dockerfile`, `worker.dockerfile`).
enum DockerfileName {
    static func matches(_ name: String) -> Bool {
        guard !name.hasSuffix(".dockerignore") else { return false }
        return name == "Dockerfile" || name.hasPrefix("Dockerfile.") || name.hasSuffix(".Dockerfile") || name.hasSuffix(".dockerfile")
    }

    /// Service visé (nil : celui du dossier) et variante (`dev`, `prod`…) d'un nom de Dockerfile.
    static func parts(_ name: String) -> (service: String?, variant: String?) {
        if name == "Dockerfile" { return (nil, nil) }
        if name.hasPrefix("Dockerfile.") { return (nil, String(name.dropFirst("Dockerfile.".count)).lowercased()) }
        let stem = String(name.dropLast(".Dockerfile".count))
        // `api.dev.Dockerfile` : service api, variante dev.
        let pieces = stem.split(separator: ".", maxSplits: 1).map(String.init)
        return (pieces[0], pieces.count > 1 ? pieces[1].lowercased() : nil)
    }

    /// Rang d'une variante : un environnement de développement d'abord, puis le Dockerfile
    /// ordinaire, puis les autres (production, CI, tests).
    static func rank(_ variant: String?) -> Int {
        guard let variant else { return 1 }
        return ["dev", "development", "local", "develop"].contains(variant) ? 0 : 2
    }
}
