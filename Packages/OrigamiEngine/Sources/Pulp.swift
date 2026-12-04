import Foundation

/// La pâte : la matière commune dont toutes les feuilles sont faites. Pour une application Node, les
/// dépendances (`node_modules`) pèsent bien plus que le code, et changent peu d'une branche à l'autre.
///
/// Une recette générée par Origami (`Mould`) installe les dépendances en deux couches, avant de copier
/// le code :
///
/// 1. `COPY .origami/pulp/base/ ./` puis l'installation : les manifestes (`package.json`, verrou,
///    configuration du gestionnaire) tels qu'ils sont sur la branche de référence du dépôt (`main`).
///    Cette couche est identique pour toutes les branches : une seule copie sur le disque de la VM, et
///    les mêmes fichiers en mémoire (cache de pages partagé entre conteneurs) ;
/// 2. `COPY .origami/pulp/branch/ ./` puis une installation incrémentale : les manifestes de la branche.
///    Seuls les paquets dont la version diffère y sont écrits ; un fichier listé dans
///    `.origami-pulp-stale` (manifeste de la référence absent de la branche : membre d'espace de travail
///    retiré, autre gestionnaire) est d'abord supprimé. Le résultat est celui d'une installation depuis
///    les manifestes de la branche ; à verrou identique, la couche est vide et vient du cache.
///
/// Ces fichiers n'existent pas dans le dépôt : ils sont ajoutés à l'archive envoyée au moteur
/// (`BuildContext.extras`), et comptent dans l'empreinte de l'image.
public enum Pulp {
    public static let baseFolder = ".origami/pulp/base"
    public static let branchFolder = ".origami/pulp/branch"
    /// Liste (une ligne par chemin) des manifestes de la référence à retirer avant la seconde installation.
    public static let staleFile = ".origami-pulp-stale"

    /// Le Dockerfile installe-t-il ses dépendances en deux couches (recette générée par Origami) ?
    public static func isLayered(_ dockerfile: String) -> Bool {
        dockerfile.contains("COPY \(baseFolder)/")
    }

    /// Fichiers qui décident des dépendances installées, relatifs au contexte.
    static let manifestNames: Set<String> = [
        "package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "pnpm-workspace.yaml",
        "yarn.lock", ".yarnrc", ".yarnrc.yml", ".npmrc", "bun.lock", "bun.lockb", ".pnpmfile.cjs",
    ]
    /// Dossiers lus en entier : version de Yarn livrée avec le dépôt, extensions, correctifs de paquets.
    static let manifestFolders = [".yarn/releases", ".yarn/plugins", ".yarn/patches", "patches"]
    static let skipped: Set<String> = ["node_modules", ".git", ".next", ".turbo", ".nx", "dist", "build", ".origami"]
    static let maxDepth = 6

    /// Manifestes d'un dossier (chemin relatif → contenu) ; vide si le dossier n'existe pas.
    public static func manifests(in directory: String) -> [String: Data] {
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath().standardizedFileURL.path
        var result: [String: Data] = [:]
        let manager = FileManager.default
        func walk(_ relative: String, depth: Int) {
            let absolute = relative.isEmpty ? root : root + "/" + relative
            guard let names = try? manager.contentsOfDirectory(atPath: absolute) else { return }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                let full = root + "/" + path
                let type = (try? manager.attributesOfItem(atPath: full))?[.type] as? FileAttributeType
                if type == .typeDirectory {
                    if manifestFolders.contains(path) {
                        collect(path)
                    } else if depth < maxDepth, !skipped.contains(name), !(name.hasPrefix(".") && name != ".yarn") {
                        walk(path, depth: depth + 1)
                    }
                } else if type == .typeRegular, manifestNames.contains(name), let data = manager.contents(atPath: full) {
                    result[path] = data
                }
            }
        }
        func collect(_ folder: String) {
            guard let enumerator = manager.enumerator(atPath: root + "/" + folder) else { return }
            while let item = enumerator.nextObject() as? String {
                let path = folder + "/" + item
                if (try? manager.attributesOfItem(atPath: root + "/" + path))?[.type] as? FileAttributeType == .typeRegular,
                   let data = manager.contents(atPath: root + "/" + path) {
                    result[path] = data
                }
            }
        }
        walk("", depth: 0)
        return result
    }

    /// Fichiers ajoutés à l'archive : manifestes de la référence et de la branche, et la liste des
    /// manifestes de la référence que la branche n'a plus. Sans référence, la branche sert des deux côtés.
    public static func extras(base: [String: Data]?, branch: [String: Data]) -> [String: Data] {
        let base = base ?? branch
        var files: [String: Data] = [:]
        for (path, data) in base { files[baseFolder + "/" + path] = data }
        for (path, data) in branch { files[branchFolder + "/" + path] = data }
        let stale = base.keys.filter { branch[$0] == nil }.sorted()
        files[branchFolder + "/" + staleFile] = Data(stale.map { $0 + "\n" }.joined().utf8)
        return files
    }

    /// Dossiers qui reçoivent un `node_modules` (ceux d'un `package.json`), relatifs au contexte.
    public static func packageFolders(_ manifests: [String: Data]) -> [String] {
        manifests.keys.filter { $0 == "package.json" || $0.hasSuffix("/package.json") }
            .map { $0 == "package.json" ? "." : String($0.dropLast("/package.json".count)) }
            .filter { !$0.hasPrefix(".yarn") && !$0.hasPrefix("patches") }
            .sorted()
    }

    /// Dossiers d'une application Next.js (`next.config.*`) et NestJS (`nest-cli.json`), relatifs au contexte.
    public static func frameworks(in directory: String) -> (next: [String], nest: [String]) {
        var next: [String] = [], nest: [String] = []
        for path in scan(directory, matching: { $0.hasPrefix("next.config.") || $0 == "nest-cli.json" }) {
            let folder = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "."
            if path.hasSuffix("nest-cli.json") { nest.append(folder) } else if !next.contains(folder) { next.append(folder) }
        }
        return (next.sorted(), nest.sorted())
    }

    /// Fichiers dont le nom satisfait `matching`, sous un dossier (sans `node_modules`, dossiers cachés
    /// ni sorties de construction), relatifs à ce dossier.
    static func scan(_ directory: String, matching: (String) -> Bool) -> [String] {
        let manager = FileManager.default
        var found: [String] = []
        func walk(_ relative: String, depth: Int) {
            let absolute = relative.isEmpty ? directory : directory + "/" + relative
            guard let names = try? manager.contentsOfDirectory(atPath: absolute) else { return }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: directory + "/" + path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    if depth < maxDepth, !skipped.contains(name), !name.hasPrefix(".") { walk(path, depth: depth + 1) }
                } else if matching(name) {
                    found.append(path)
                }
            }
        }
        walk("", depth: 0)
        return found
    }

    /// Recette du mode direct : le Dockerfile sans la copie du code (`COPY . .`) ni les `RUN` qui la
    /// suivent (ils dépendent du code : lancés au démarrage), et la commande de l'image. Nil si le
    /// Dockerfile n'installe pas ses dépendances à part.
    public static func dependencyRecipe(_ dockerfile: String) -> (dockerfile: String, setup: [String], command: [String]?)? {
        guard isLayered(dockerfile) else { return nil }
        var lines: [String] = [], setup: [String] = [], command: [String]?
        var copied = false
        for line in dockerfile.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !copied, trimmed == "COPY . ." {
                copied = true
                continue
            }
            if copied, trimmed.hasPrefix("RUN ") {
                setup.append(String(trimmed.dropFirst(4)))
                continue
            }
            if trimmed.hasPrefix("CMD ["), let data = trimmed.dropFirst(4).data(using: .utf8) {
                command = try? JSONDecoder().decode([String].self, from: data)
            }
            lines.append(line)
        }
        return copied ? (lines.joined(separator: "\n"), setup, command) : nil
    }

    /// Installations reconnues dans une recette générée, et leur forme incrémentale.
    static let installs: [String: String] = [
        "npm ci": "npm install --no-audit --no-fund", "npm install": "npm install --no-audit --no-fund",
        "pnpm install --frozen-lockfile": "pnpm install --frozen-lockfile", "pnpm install": "pnpm install",
        "yarn install": "yarn install", "bun install": "bun install",
    ]
    /// Scripts d'installation sans lien avec le code du dépôt.
    static let harmlessScripts = ["husky", "is-ci", "only-allow", "npx only-allow", "patch-package", "npx patch-package"]

    /// Recette générée par Origami avant les couches communes (`COPY . .` puis l'installation) mise en
    /// deux couches ; nil si ce n'en est pas une, ou si un script d'installation lit le code du dépôt.
    public static func layered(_ dockerfile: String, manifests: [String: Data]) -> String? {
        guard dockerfile.hasPrefix("# Dockerfile généré par Origami"), !isLayered(dockerfile) else { return nil }
        for (path, data) in manifests where path == "package.json" || path.hasSuffix("/package.json") {
            let scripts = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["scripts"] as? [String: Any] ?? [:]
            for key in ["preinstall", "install", "postinstall", "prepare"] {
                if let script = scripts[key] as? String, !harmlessScripts.contains(where: script.hasPrefix) { return nil }
            }
        }
        var lines = dockerfile.components(separatedBy: "\n")
        guard let copy = lines.firstIndex(of: "COPY . ."), copy + 1 < lines.count, lines[copy + 1].hasPrefix("RUN "),
              let again = installs[String(lines[copy + 1].dropFirst(4))] else { return nil }
        let install = String(lines[copy + 1].dropFirst(4))
        lines.replaceSubrange(copy...(copy + 1), with: [
            "COPY \(baseFolder)/ ./", "RUN \(install)", "COPY \(branchFolder)/ ./", "RUN \(reinstall(again))", "COPY . .",
        ])
        return lines.joined(separator: "\n")
    }

    /// Commande de la seconde installation : retire les manifestes périmés, puis installe.
    public static func reinstall(_ install: String) -> String {
        "while IFS= read -r f; do rm -f -- \"$f\"; done < \(staleFile) && rm -f \(staleFile) && \(install)"
    }
}
