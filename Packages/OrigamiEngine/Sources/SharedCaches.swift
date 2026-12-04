import Foundation

/// Caches partagés des gestionnaires de paquets, ajoutés aux constructions BuildKit.
///
/// Les services d'un même projet installent souvent les mêmes dépendances (vingt services NestJS,
/// le même `pnpm install` presque à l'identique) : chaque construction les retélécharge. Avant
/// l'envoi, Origami ajoute à chaque `RUN` qui appelle un gestionnaire de paquets un montage de cache
/// BuildKit (`--mount=type=cache`), commun aux constructions d'un même projet : un paquet n'est
/// téléchargé qu'une fois pour tous ses services et toutes ses branches. Un cache n'est jamais
/// partagé entre projets : une construction peut écrire dans le cache (module Go, jar Maven, roue pip
/// réutilisés sans vérification), un dépôt tiers importé ne doit pas pouvoir piéger les autres projets.
///
/// Seule la copie envoyée au moteur change, jamais le Dockerfile du dépôt. Le cache ne change pas le
/// résultat (les fichiers installés sont les mêmes) : l'image et son empreinte restent celles du
/// Dockerfile d'origine. Une instruction qui monte déjà un cache, ou qui tourne sous un autre
/// utilisateur que root (dossiers de cache différents), est laissée telle quelle.
public enum SharedCaches {
    /// Un gestionnaire : ce qui l'identifie dans une commande, et le dossier de cache de root.
    struct Manager: @unchecked Sendable {
        let id: String
        let pattern: Regex<AnyRegexOutput>
        let target: String
    }

    static let managers: [Manager] = [
        Manager(id: "pnpm", pattern: try! Regex(#"(^|[\s;&|(])pnpm\s+(install|i|add|fetch)\b"#), target: "/root/.local/share/pnpm/store"),
        Manager(id: "npm", pattern: try! Regex(#"(^|[\s;&|(])npm\s+(ci|install|i)\b"#), target: "/root/.npm"),
        Manager(id: "yarn", pattern: try! Regex(#"(^|[\s;&|(])yarn(\s+install\b|\s*($|&|;|\|))"#), target: "/usr/local/share/.cache/yarn"),
        Manager(id: "pip", pattern: try! Regex(#"(^|[\s;&|(/])pip3?\s+install\b"#), target: "/root/.cache/pip"),
        Manager(id: "go", pattern: try! Regex(#"(^|[\s;&|(])go\s+(mod\s+download|build|install)\b"#), target: "/root/go/pkg/mod"),
        Manager(id: "maven", pattern: try! Regex(#"(^|[\s;&|(/])mvnw?\s"#), target: "/root/.m2"),
        Manager(id: "gradle", pattern: try! Regex(#"(^|[\s;&|(/])gradlew?\s"#), target: "/root/.gradle"),
        Manager(id: "cargo", pattern: try! Regex(#"(^|[\s;&|(])cargo\s+(build|fetch|install)\b"#), target: "/usr/local/cargo/registry"),
    ]

    /// Outils de construction du contexte dont le cache sert d'une branche à l'autre : `next build` ne
    /// recompile que les modules changés (`.next/cache`), Turborepo et Nx restaurent les paquets d'un
    /// monorepo dont les sources n'ont pas changé. Ces caches sont propres à un service (`unit`) : deux
    /// applications différentes s'invalideraient l'une l'autre.
    public struct BuildTools: Sendable, Hashable {
        /// Dossiers des applications Next.js, relatifs au contexte.
        public var next: [String] = []
        public var turbo = false
        public var nx = false
        /// Service (dépôt de l'étiquette d'image : `origami/<projet>-<service>`).
        public var unit = ""

        public init(next: [String] = [], turbo: Bool = false, nx: Bool = false, unit: String = "") {
            self.next = next
            self.turbo = turbo
            self.nx = nx
            self.unit = unit
        }

        /// Outils présents dans un dossier de contexte.
        public static func scan(_ directory: String, unit: String) -> BuildTools {
            let manager = FileManager.default
            return BuildTools(next: Pulp.frameworks(in: directory).next,
                              turbo: manager.fileExists(atPath: directory + "/turbo.json"),
                              nx: manager.fileExists(atPath: directory + "/nx.json"), unit: unit)
        }

        var isEmpty: Bool { next.isEmpty && !turbo && !nx }
    }

    /// Commande de construction d'une application (`next build`, `npm run build`, `turbo run build`…).
    nonisolated(unsafe) static let buildPattern = try! Regex(#"(^|[\s;&|(/])((next|nest|turbo|nx|tsc|vite)\s+(run\s+)?build|(npm|pnpm|yarn|bun)\s+(run\s+)?build)\b"#)

    /// Dockerfile sans sa directive `# syntax=` quand elle désigne le frontend officiel
    /// (`docker/dockerfile:1.x`) ; nil sinon. BuildKit devrait télécharger cette image de frontend, ce
    /// qu'il ne sait pas faire sans session (« no active sessions ») ; le frontend intégré au moteur
    /// couvre ces versions (montages de cache, heredocs…).
    public static func withoutOfficialSyntax(_ dockerfile: String) -> String? {
        var lines = dockerfile.components(separatedBy: "\n")
        // La directive ne vaut qu'en tête, avant toute instruction ou ligne vide.
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { return nil }
            let directive = trimmed.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
            guard directive.hasPrefix("syntax"), let equal = directive.firstIndex(of: "=") else { continue }
            let image = directive[directive.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            let official = ["docker/dockerfile:1", "docker.io/docker/dockerfile:1"].contains { image.hasPrefix($0) }
            guard official else { return nil }
            lines.remove(at: index)
            return lines.joined(separator: "\n")
        }
        return nil
    }

    /// Images de base d'un Dockerfile (`FROM image [AS nom]`), sans les étapes internes, `scratch`
    /// ni les références qui dépendent d'un argument (`FROM node:${VERSION}`).
    public static func baseImages(_ dockerfile: String) -> [String] {
        var stages = Set<String>()
        var images: [String] = []
        for line in dockerfile.components(separatedBy: "\n") {
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.first?.uppercased() == "FROM" else { continue }
            let rest = words.dropFirst().filter { !$0.hasPrefix("--") }
            guard let image = rest.first else { continue }
            if rest.count >= 3, rest[rest.startIndex + 1].uppercased() == "AS" { stages.insert(rest[rest.startIndex + 2].lowercased()) }
            let lower = image.lowercased()
            guard lower != "scratch", !image.contains("$"), !stages.contains(lower), !images.contains(image) else { continue }
            images.append(image)
        }
        return images
    }

    /// Dockerfile enrichi, ou nil s'il n'y a rien à ajouter.
    /// - Parameter scope: identifiant non devinable du domaine de confiance (le projet), voir `Vat`.
    public static func enrich(_ dockerfile: String, scope: String, tools: BuildTools = BuildTools()) -> String? {
        func clean(_ text: String, _ length: Int) -> String { String(text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(length)) }
        let scope = clean(scope, 48)
        let unit = clean(tools.unit.split(separator: "/").last.map(String.init) ?? "", 48)
        var changed = false
        var user = "root"
        // Dossier courant (`WORKDIR`) et dossier où le contexte a été copié (`COPY . <dossier>`).
        var workdir = "/"
        var root: String?
        func resolve(_ path: String) -> String {
            let joined = path.hasPrefix("/") ? path : (workdir.hasSuffix("/") ? workdir : workdir + "/") + path
            var parts: [Substring] = []
            for part in joined.split(separator: "/") where part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(part) }
            }
            return "/" + parts.joined(separator: "/")
        }
        func buildMounts(_ body: Substring) -> [String] {
            guard !tools.isEmpty, body.contains(buildPattern) else { return [] }
            let base = root ?? workdir
            func at(_ relative: String) -> String { relative == "." ? base : (base.hasSuffix("/") ? base : base + "/") + relative }
            var mounts: [(id: String, target: String)] = tools.next.map { ("next-" + clean($0 == "." ? "root" : $0, 32), at($0) + "/.next/cache") }
            if tools.turbo { mounts.append(("turbo", at(".turbo/cache"))) }
            if tools.nx { mounts.append(("nx", at(".nx/cache"))) }
            // Verrouillé : deux branches qui construisent la même application ne l'écrivent pas en même temps.
            return mounts.map { "--mount=type=cache,id=origami-\(scope)-\(unit)-\($0.id),target=\($0.target),sharing=locked" }
        }
        var lines: [String] = []
        // Instructions sur plusieurs lignes (« \ » en fin de ligne) : traitées d'un bloc.
        var pending: [String] = []
        func flush() {
            guard !pending.isEmpty else { return }
            let instruction = pending.joined(separator: "\n")
            pending = []
            let trimmed = instruction.drop { $0 == " " || $0 == "\t" }
            let keyword = trimmed.prefix { !$0.isWhitespace }.uppercased()
            switch keyword {
            case "FROM":
                user = "root"
                workdir = "/"
                root = nil
            case "WORKDIR":
                workdir = resolve(String(trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)))
            case "COPY", "ADD":
                // `COPY . .`, `COPY . /app` : le contexte entier, hors options (`--chown`, `--link`).
                let words = trimmed.split(whereSeparator: \.isWhitespace).dropFirst().filter { !$0.hasPrefix("--") }
                if words.count == 2, words.first == "." || words.first == "./" { root = resolve(String(words.last!)) }
            case "USER":
                user = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            case "RUN" where user == "root" || user == "0" || user.hasPrefix("root:") || user.hasPrefix("0:"):
                let body = trimmed.dropFirst(3)
                if !body.contains("--mount=type=cache") {
                    let mounts = managers.filter { body.contains($0.pattern) }
                        .map { "--mount=type=cache,id=origami-\(scope)-\($0.id),target=\($0.target),sharing=shared" }
                        + buildMounts(body)
                    if !mounts.isEmpty {
                        let indent = instruction.prefix { $0 == " " || $0 == "\t" }
                        lines.append(indent + "RUN " + mounts.joined(separator: " ") + body)
                        changed = true
                        return
                    }
                }
            default:
                break
            }
            lines.append(instruction)
        }
        for line in dockerfile.components(separatedBy: "\n") {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if pending.isEmpty && (stripped.hasPrefix("#") || stripped.isEmpty) {
                lines.append(line)
                continue
            }
            pending.append(line)
            if !stripped.hasSuffix("\\") { flush() }
        }
        flush()
        return changed ? lines.joined(separator: "\n") : nil
    }
}
