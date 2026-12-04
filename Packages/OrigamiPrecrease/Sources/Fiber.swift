import Foundation
import OrigamiCore

/// La fibre : ce dont une application est faite (langage, framework, gestionnaire de paquets,
/// services qu'elle attend), lue dans ses manifestes (`package.json`, `pyproject.toml`, `go.mod`…).
/// Elle explique l'architecture dans le rapport et, pour un dossier sans Dockerfile, donne la
/// matière du Dockerfile généré par `Mould`. Rien n'est exécuté : on lit des fichiers, c'est tout.
struct Fiber: Hashable {
    enum Language: String, Hashable, CaseIterable {
        case node = "Node.js", python = "Python", go = "Go", ruby = "Ruby", php = "PHP", java = "Java", rust = "Rust"
    }

    var language: Language
    /// Dossier de l'application, relatif au dépôt.
    var folder: String
    /// Nom proposé pour le service.
    var name: String
    /// Manifeste principal (`apps/web/package.json`).
    var manifest: String
    var framework: String?
    var packageManager: String?
    /// Image de base de la recette générée (`node:22-slim`).
    var image: String
    /// Contexte de construction : dossier du fichier de verrouillage, ou racine de l'espace de travail.
    var context: String
    /// Paquets système (apt) nécessaires aux dépendances natives.
    var systemPackages: [String] = []
    /// Instructions placées juste après `FROM` (outil copié d'une autre image, `corepack enable`…).
    var prelude: [String] = []
    /// Commandes d'installation, lancées à la racine du contexte une fois le code copié.
    var setup: [String] = []
    /// Installation des dépendances avant le code, en deux couches (voir `Pulp` et `Mould`) : depuis
    /// les manifestes de la branche de référence, puis, incrémentale, depuis ceux de la branche.
    var install: String?
    var reinstall: String?
    /// Commande du service, lancée dans le dossier de l'application.
    var command: [String] = []
    /// Variables posées dans l'image (écoute sur toutes les interfaces, port).
    var env: [String: String] = [:]
    var port: Int?
    /// Le port n'est que la valeur par défaut du framework : une variable `PORT` l'emporte.
    var defaultPort = true
    /// Preuves : `apps/web/package.json : dependencies.next`.
    var evidence: [String] = []
    /// Services d'infrastructure attendus d'après les dépendances, avec leur preuve.
    var kits: [Kit: String] = [:]
    /// Raison pour laquelle ce n'est pas un service (librairie partagée, module sans point d'entrée).
    var library: String?
    /// Remarques pour le rapport (module FastAPI introuvable…).
    var notes: [String] = []

    /// Dossier de l'application relatif au contexte (`apps/web`, ou `.`).
    var relativeFolder: String {
        if context == "." { return folder }
        if folder == context { return "." }
        return String(folder.dropFirst(context.count + 1))
    }
}

/// Ce qu'un dépôt contient : applications, librairies, organisation (monorepo, outils).
struct FiberSurvey {
    var apps: [Fiber] = []
    var libraries: [Fiber] = []
    /// Organisation reconnue : `espaces de travail pnpm (pnpm-workspace.yaml)`, `Turborepo (turbo.json)`.
    var layout: [String] = []
    var manifests: [String] = []

    /// Pile d'un dossier (application, sinon librairie), pour enrichir un service Compose ou Dockerfile.
    func fiber(at folder: String) -> Fiber? {
        apps.first { $0.folder == folder } ?? libraries.first { $0.folder == folder }
    }
}

/// Lecteur de manifestes : reconnaît les piles courantes et les monorepos.
struct FiberReader {
    let stock: PaperStock

    static let manifestNames: Set<String> = [
        "package.json", "pyproject.toml", "requirements.txt", "Pipfile", "manage.py", "go.mod", "Gemfile",
        "composer.json", "pom.xml", "build.gradle", "build.gradle.kts", "Cargo.toml",
    ]
    /// Dossiers d'exemples, de tests ou de documentation : jamais des services.
    static let skippedFolders: Set<String> = [
        "test", "tests", "__tests__", "e2e", "example", "examples", "docs", "doc", "fixtures", "samples",
        "sample", "scripts", "templates", "testdata", "benchmarks",
    ]
    static let maxDepth = 3

    /// Un chemin repris tel quel dans un Dockerfile généré ne contient que des caractères sûrs.
    static func isSafe(_ text: String) -> Bool {
        !text.isEmpty && text.range(of: #"^[A-Za-z0-9._@+/:-]+$"#, options: .regularExpression) != nil
    }

    func survey() -> FiberSurvey {
        var survey = FiberSurvey()
        survey.manifests = stock.files { Self.manifestNames.contains($0) }.filter { path in
            let parts = path.split(separator: "/").dropLast()
            return parts.count <= Self.maxDepth && !parts.contains { Self.skippedFolders.contains($0.lowercased()) }
                && Self.isSafe(path)
        }
        let members = nodeWorkspaces(layout: &survey.layout)
        let folders = Set(survey.manifests.map(\.folder)).sorted {
            ($0 == "." ? 0 : $0.split(separator: "/").count, $0) < ($1 == "." ? 0 : $1.split(separator: "/").count, $1)
        }
        for folder in folders {
            for fiber in read(folder: folder, members: members) {
                if fiber.library == nil { survey.apps.append(fiber) } else { survey.libraries.append(fiber) }
            }
        }
        return survey
    }

    // MARK: Lecture d'un dossier

    func read(folder: String, members: Set<String>) -> [Fiber] {
        var others: [Fiber] = []
        if let fiber = python(folder) { others.append(fiber) }
        if let fiber = ruby(folder) { others.append(fiber) }
        if let fiber = php(folder) { others.append(fiber) }
        if let fiber = java(folder) { others.append(fiber) }
        if let fiber = rust(folder) { others.append(fiber) }
        others += go(folder)
        let node = node(folder, members: members)
        let apps = others.filter { $0.library == nil }
        if !apps.isEmpty {
            // Un package.json à côté d'une application d'un autre langage (Rails, Laravel, Django)
            // sert à ses ressources front : il ne fait pas un service de plus.
            if let node, node.library == nil {
                var first = apps[0]
                first.evidence.append("\(node.manifest) : outils front (\(node.framework ?? "scripts")) de l'application")
                return [first] + apps.dropFirst()
            }
            return apps
        }
        return (node.map { [$0] } ?? []) + others
    }

    func text(_ path: String) -> String? {
        (try? stock.read(path)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
    }

    func json(_ path: String) -> [String: JSONValue]? {
        guard let data = (try? stock.read(path)) ?? nil else { return nil }
        return (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue
    }

    func name(of folder: String) -> String {
        folder == "." ? stock.name : (folder as NSString).lastPathComponent
    }

    /// Premier numéro de version d'un texte (`>=20.11` → 20, `^3.11` → 3.11 avec `minor`).
    static func version(_ text: String?, minor: Bool = false) -> String? {
        guard let text else { return nil }
        let pattern = minor ? #"[0-9]+\.[0-9]+"# : #"[0-9]+"#
        return text.range(of: pattern, options: .regularExpression).map { String(text[$0]) }
    }

    /// Dépendance citée comme mot entier dans un manifeste texte (requirements, pyproject, Gemfile).
    static func mentions(_ text: String, _ name: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return text.range(of: #"(?i)(^|[\s"'\[,(])"# + escaped + #"($|[\s"'\],;=<>~!(\[])"#, options: .regularExpression) != nil
    }

    // MARK: Node.js

    /// Framework : paquet, nom, port par défaut, binaire du script de développement et option d'écoute.
    static let nodeFrameworks: [(package: String, name: String, port: Int, binary: String?, host: [String])] = [
        ("next", "Next.js", 3000, nil, []),
        ("nuxt", "Nuxt", 3000, nil, []),
        ("@nestjs/core", "NestJS", 3000, nil, []),
        ("@remix-run/dev", "Remix", 3000, nil, []),
        ("astro", "Astro", 4321, "astro", ["--host", "0.0.0.0"]),
        ("@sveltejs/kit", "SvelteKit", 5173, "vite", ["--host", "0.0.0.0"]),
        ("@angular/core", "Angular", 4200, "ng", ["--host", "0.0.0.0"]),
        ("gatsby", "Gatsby", 8000, "gatsby", ["-H", "0.0.0.0"]),
        ("react-scripts", "Create React App", 3000, nil, []),
        ("vite", "Vite", 5173, "vite", ["--host", "0.0.0.0"]),
        ("express", "Express", 3000, nil, []),
        ("fastify", "Fastify", 3000, nil, []),
        ("koa", "Koa", 3000, nil, []),
        ("@hapi/hapi", "hapi", 3000, nil, []),
        ("hono", "Hono", 3000, nil, []),
    ]
    static let serverFrameworks: Set<String> = ["Express", "Fastify", "Koa", "hapi", "Hono", "NestJS"]

    static let nodeKits: [(package: String, kit: Kit)] = [
        ("pg", .postgres), ("postgres", .postgres), ("pg-promise", .postgres), ("slonik", .postgres),
        ("mysql", .mysql), ("mysql2", .mysql),
        ("mongoose", .mongo), ("mongodb", .mongo),
        ("redis", .redis), ("ioredis", .redis), ("bullmq", .redis), ("bull", .redis), ("@redis/client", .redis),
        ("amqplib", .rabbitmq), ("amqp-connection-manager", .rabbitmq),
        ("kafkajs", .kafka), ("node-rdkafka", .kafka),
        ("@elastic/elasticsearch", .elasticsearch), ("@opensearch-project/opensearch", .opensearch),
        ("minio", .minio),
    ]

    /// Espaces de travail npm/yarn/pnpm : dossiers membres, et organisation notée dans `layout`.
    func nodeWorkspaces(layout: inout [String]) -> Set<String> {
        var globs: [String] = []
        if let root = json("package.json") {
            let declared = root["workspaces"]?.arrayValue ?? root["workspaces"]?.objectValue?["packages"]?.arrayValue ?? []
            if !declared.isEmpty {
                globs += declared.compactMap(\.stringValue)
                let manager = nodeManager(folder: ".", package: root).name
                layout.append("espaces de travail \(manager) (package.json : workspaces)")
            }
        }
        if let data = (try? stock.read("pnpm-workspace.yaml")) ?? nil,
           let list = (try? FoldingPaper.load(data))?.objectValue?["packages"]?.arrayValue {
            globs += list.compactMap(\.stringValue)
            layout.append("espaces de travail pnpm (pnpm-workspace.yaml)")
        }
        for (file, tool) in [("turbo.json", "Turborepo"), ("nx.json", "Nx"), ("lerna.json", "Lerna"), ("rush.json", "Rush")] where stock.exists(file) {
            layout.append("\(tool) (\(file))")
        }
        guard !globs.isEmpty else { return [] }
        let included = globs.filter { !$0.hasPrefix("!") }
        let excluded = globs.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        return Set(stock.files { $0 == "package.json" }.map(\.folder).filter { folder in
            folder != "." && included.contains { Self.glob($0, matches: folder) } && !excluded.contains { Self.glob($0, matches: folder) }
        })
    }

    /// Motif d'espace de travail (`apps/*`, `packages/**`, `./services/api`).
    static func glob(_ pattern: String, matches path: String) -> Bool {
        var cleaned = pattern
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        var regex = "^"
        var characters = Array(cleaned)[...]
        while let character = characters.popFirst() {
            if character == "*" {
                if characters.first == "*" {
                    characters.removeFirst()
                    regex += ".*"
                } else {
                    regex += "[^/]*"
                }
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        return path.range(of: regex + "$", options: .regularExpression) != nil
    }

    /// Gestionnaire de paquets (`packageManager`, sinon fichier de verrouillage du dossier ou d'un
    /// parent) et dossier de ce fichier.
    func nodeManager(folder: String, package: [String: JSONValue]) -> (name: String, lockFolder: String?, evidence: String?) {
        let locks = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lockb", "bun"), ("bun.lock", "bun"), ("package-lock.json", "npm")]
        var directory = folder
        while true {
            for (file, manager) in locks where stock.exists(directory.joined(file)) {
                return (manager, directory, directory.joined(file))
            }
            if directory == "." { break }
            directory = directory.folder
        }
        let declared = package["packageManager"]?.stringValue ?? json("package.json")?["packageManager"]?.stringValue
        if let declared, let name = declared.split(separator: "@").first.map(String.init), ["npm", "pnpm", "yarn", "bun"].contains(name) {
            return (name, nil, "packageManager \(declared)")
        }
        return ("npm", nil, nil)
    }

    func node(_ folder: String, members: Set<String>) -> Fiber? {
        let manifest = folder.joined("package.json")
        guard let package = json(manifest) else { return nil }
        // Racine d'un monorepo : ses membres sont les applications.
        if folder == ".", !members.isEmpty { return nil }
        // Paquet → section qui le déclare (`dependencies` l'emporte sur `devDependencies`).
        var dependencies: [String: String] = [:]
        for section in ["devDependencies", "dependencies"] {
            for name in (package[section]?.objectValue ?? [:]).keys { dependencies[name] = section }
        }
        let scripts = (package["scripts"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
        let manager = nodeManager(folder: folder, package: package)
        let context = manager.lockFolder ?? (members.contains(folder) ? "." : folder)

        var fiber = Fiber(language: .node, folder: folder, name: name(of: folder), manifest: manifest, image: "node:22-slim", context: context)
        fiber.packageManager = manager.name
        let framework = Self.nodeFrameworks.first { dependencies[$0.package] != nil }
        if let framework {
            fiber.framework = framework.name
            fiber.port = framework.port
            fiber.evidence.append("\(manifest) : \(dependencies[framework.package] ?? "dependencies").\(framework.package)")
        }
        if let evidence = manager.evidence { fiber.evidence.append("\(evidence) → \(manager.name)") }
        if members.contains(folder) { fiber.evidence.append("membre de l'espace de travail") }

        // Script de lancement : développement d'abord ; une compilation en veille n'en est pas un.
        func isWatchBuild(_ script: String) -> Bool {
            let first = script.split(separator: " ").first.map(String.init) ?? ""
            let builders: Set<String> = ["tsc", "tsup", "rollup", "babel", "unbuild", "microbundle", "esbuild", "swc", "webpack", "tsdown"]
            return builders.contains(first) || script.hasPrefix("vite build")
        }
        let script = ["dev", "start:dev", "develop", "serve", "start"].first { scripts[$0].map { !isWatchBuild($0) } ?? false }
        let sharedFolder = ["packages", "libs", "lib", "shared"].contains(folder.split(separator: "/").first.map(String.init) ?? "")
        if script == nil, let framework, Self.serverFrameworks.contains(framework.name), let main = package["main"]?.stringValue, Self.isSafe(main) {
            fiber.command = ["node", main]
            fiber.evidence.append("\(manifest) : main \(main)")
        } else if let script, framework != nil || !sharedFolder {
            fiber.command = Self.run(manager.name, script)
            if let framework, let binary = framework.binary, let text = scripts[script], text.hasPrefix(binary),
               !text.contains("--host"), !text.contains(" -H ") {
                fiber.command += manager.name == "npm" ? ["--"] + framework.host : framework.host
            }
            fiber.evidence.append("\(manifest) : scripts.\(script)")
            if let text = scripts[script], let port = Self.scriptPort(text) {
                fiber.port = port
                fiber.defaultPort = false
                fiber.evidence.append("port \(port) lu dans scripts.\(script)")
            }
        } else {
            fiber.library = sharedFolder ? "paquet partagé (\(folder.split(separator: "/").first ?? ""))" : "ni framework web ni script dev/start"
            return fiber
        }
        if fiber.port == nil, framework == nil { fiber.port = 3000 }
        guard Self.isSafe(fiber.relativeFolder), Self.isSafe(script ?? "start") else {
            fiber.library = "nom de dossier ou de script inattendu : recette non générée"
            return fiber
        }

        // Version de Node : engines.node, .nvmrc ou .node-version, 22 par défaut.
        var version = 22
        let declared = package["engines"]?.objectValue?["node"]?.stringValue
            ?? [folder, context, "."].lazy.compactMap { self.text($0.joined(".nvmrc")) ?? self.text($0.joined(".node-version")) }.first
        if let declared, let major = Self.version(declared).flatMap(Int.init), major >= 16 {
            version = declared.contains(">") ? max(major, 22) : major
        }
        fiber.image = manager.name == "bun" ? "oven/bun:1" : "node:\(version)-slim"
        if manager.name == "pnpm" || manager.name == "yarn" { fiber.prelude.append("RUN corepack enable") }
        let locked = manager.lockFolder != nil
        let install: (first: String, again: String) = switch manager.name {
        case "pnpm": locked ? ("pnpm install --frozen-lockfile", "pnpm install --frozen-lockfile") : ("pnpm install", "pnpm install")
        case "yarn": ("yarn install", "yarn install")
        case "bun": ("bun install", "bun install")
        // `npm ci` repart de zéro : la seconde installation, incrémentale, passe par `npm install`.
        default: locked ? ("npm ci", "npm install --no-audit --no-fund") : ("npm install", "npm install --no-audit --no-fund")
        }
        // Installer avant de copier le code suppose que l'installation ne le lise pas : un script
        // `postinstall` qui lance un fichier du dépôt garde l'installation après la copie.
        let lifecycle = [package, folder == "." ? nil : json("package.json")].compactMap { $0 }.flatMap { manifest in
            ["preinstall", "install", "postinstall", "prepare"].compactMap { manifest["scripts"]?.objectValue?[$0]?.stringValue }
        }
        let harmless = ["husky", "is-ci", "only-allow", "npx only-allow", "patch-package", "npx patch-package"]
        if let script = lifecycle.first(where: { script in !harmless.contains { script.hasPrefix($0) } }) {
            fiber.setup.append(install.first)
            fiber.notes.append("\(folder) : dépendances installées après la copie du code (script « \(script) »), sans couche commune aux branches")
        } else {
            fiber.install = install.first
            fiber.reinstall = install.again
        }
        if dependencies["prisma"] != nil || dependencies["@prisma/client"] != nil {
            fiber.systemPackages.append("openssl")
            let exec = ["pnpm": "pnpm exec", "yarn": "yarn", "bun": "bunx"][manager.name] ?? "npx"
            let relative = fiber.relativeFolder
            fiber.setup.append((relative == "." ? "" : "cd \(relative) && ") + "\(exec) prisma generate")
            for schema in ["prisma/schema.prisma", "schema.prisma"] {
                if let text = text(folder.joined(schema)), let provider = Self.prismaProvider(text) {
                    let kit: Kit? = ["postgresql": .postgres, "postgres": .postgres, "mysql": .mysql, "mongodb": .mongo][provider]
                    if let kit { fiber.kits[kit] = "\(folder.joined(schema)) : provider \(provider)" }
                    break
                }
            }
        }
        fiber.env["HOST"] = "0.0.0.0"
        if let port = fiber.port { fiber.env["PORT"] = String(port) }
        for (package, kit) in Self.nodeKits where fiber.kits[kit] == nil {
            if dependencies[package] != nil { fiber.kits[kit] = "dépendance \(package) (\(manifest))" }
        }
        return fiber
    }

    static func run(_ manager: String, _ script: String) -> [String] {
        [manager, "run", script]
    }

    /// Port écrit dans un script (`next dev -p 4000`, `--port=5174`, `PORT=4000 node server.js`).
    static func scriptPort(_ script: String) -> Int? {
        let pattern = #"(?:--port[ =]|(?:^|\s)-p[ =]?|PORT=)([0-9]{2,5})"#
        guard let range = script.range(of: pattern, options: .regularExpression) else { return nil }
        let digits = script[range].reversed().prefix { $0.isNumber }.reversed()
        return Int(String(digits)).flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    /// `provider = "postgresql"` dans le bloc `datasource` d'un schéma Prisma.
    static func prismaProvider(_ schema: String) -> String? {
        guard let block = schema.range(of: #"datasource\s+\w+\s*\{[^}]*\}"#, options: .regularExpression),
              let provider = schema[block].range(of: #"provider\s*=\s*"[a-z]+""#, options: .regularExpression) else { return nil }
        return schema[provider].split(separator: "\"").dropFirst().first.map(String.init)
    }

    // MARK: Python

    static let pythonKits: [(package: String, kit: Kit)] = [
        ("psycopg", .postgres), ("psycopg2", .postgres), ("psycopg2-binary", .postgres), ("asyncpg", .postgres), ("pg8000", .postgres),
        ("pymysql", .mysql), ("mysqlclient", .mysql), ("aiomysql", .mysql), ("asyncmy", .mysql),
        ("pymongo", .mongo), ("motor", .mongo), ("mongoengine", .mongo), ("beanie", .mongo),
        ("redis", .redis), ("django-redis", .redis), ("rq", .redis), ("aioredis", .redis),
        ("pika", .rabbitmq), ("aio-pika", .rabbitmq),
        ("kafka-python", .kafka), ("confluent-kafka", .kafka), ("aiokafka", .kafka),
        ("elasticsearch", .elasticsearch), ("opensearch-py", .opensearch), ("minio", .minio),
    ]

    func python(_ folder: String) -> Fiber? {
        let files = ["pyproject.toml", "requirements.txt", "requirements/base.txt", "requirements/dev.txt", "Pipfile"]
        let texts = files.compactMap { file in text(folder.joined(file)).map { (folder.joined(file), $0) } }
        let hasManage = stock.exists(folder.joined("manage.py"))
        guard !texts.isEmpty || hasManage else { return nil }
        let all = texts.map { $0.1 }.joined(separator: "\n")
        let manifest = texts.first?.0 ?? folder.joined("manage.py")
        var fiber = Fiber(language: .python, folder: folder, name: name(of: folder), manifest: manifest, image: "python:3.12-slim", context: folder)
        func cite(_ package: String) -> String {
            let file = texts.first { Self.mentions($0.1, package) }?.0 ?? manifest
            return "\(file) : \(package)"
        }

        if hasManage || Self.mentions(all, "django") {
            fiber.framework = "Django"
            fiber.port = 8000
            fiber.command = ["python", "manage.py", "runserver", "0.0.0.0:8000"]
            fiber.evidence.append(hasManage ? "\(folder.joined("manage.py"))" : cite("django"))
            if !hasManage { fiber.notes.append("\(folder) : manage.py introuvable, commande Django à vérifier") }
        } else if Self.mentions(all, "fastapi") {
            fiber.framework = "FastAPI"
            fiber.port = 8000
            fiber.evidence.append(cite("fastapi"))
            let target = pythonApplication(folder, marker: "FastAPI")
            var command = ["uvicorn", target?.module ?? "main:app", "--host", "0.0.0.0", "--port", "8000", "--reload"]
            if let directory = target?.directory { command += ["--app-dir", directory] }
            fiber.command = command
            if let target { fiber.evidence.append("\(target.file) : application FastAPI") } else {
                fiber.notes.append("\(folder) : application FastAPI introuvable (main.py, app/main.py…), commande à vérifier")
            }
        } else if Self.mentions(all, "flask") {
            fiber.framework = "Flask"
            fiber.port = 5000
            fiber.evidence.append(cite("flask"))
            let target = pythonApplication(folder, marker: "Flask")
            fiber.command = ["flask", "--app", target?.module ?? "app", "run", "--host", "0.0.0.0", "--port", "5000", "--debug"]
            if let target { fiber.evidence.append("\(target.file) : application Flask") }
        } else {
            fiber.library = "Python sans framework web reconnu (Django, FastAPI, Flask)"
            return fiber
        }

        // Version : requires-python, .python-version ; 3.12 par défaut.
        let declared = all.range(of: #"requires-python\s*=\s*"[^"]+""#, options: .regularExpression).map { String(all[$0]) }
            ?? text(folder.joined(".python-version"))
        if let declared, let version = Self.version(declared, minor: true) {
            // Un minimum (`>=3.10`) prend la 3.12 ; une version précise est respectée.
            let minor = version.split(separator: ".").last.flatMap { Int($0) } ?? 0
            fiber.image = declared.contains(">") && minor < 12 ? "python:3.12-slim" : "python:\(version)-slim"
        }
        fiber.env = ["PYTHONUNBUFFERED": "1", "PORT": String(fiber.port ?? 8000)]
        if stock.exists(folder.joined("requirements.txt")) {
            fiber.packageManager = "pip"
            fiber.setup.append("pip install --no-cache-dir -r requirements.txt")
        } else if stock.exists(folder.joined("uv.lock")) {
            fiber.packageManager = "uv"
            fiber.setup.append("pip install --no-cache-dir uv && uv sync --frozen")
            fiber.env["UV_PROJECT_ENVIRONMENT"] = "/usr/local"
        } else if stock.exists(folder.joined("poetry.lock")) {
            fiber.packageManager = "poetry"
            fiber.setup.append("pip install --no-cache-dir poetry && poetry config virtualenvs.create false && poetry install --no-root --no-interaction")
        } else if stock.exists(folder.joined("Pipfile")) {
            fiber.packageManager = "pipenv"
            fiber.setup.append("pip install --no-cache-dir pipenv && pipenv install --system --dev")
        } else if let requirements = texts.first(where: { $0.0.hasSuffix(".txt") })?.0 {
            fiber.packageManager = "pip"
            let relative = folder == "." ? requirements : String(requirements.dropFirst(folder.count + 1))
            fiber.setup.append("pip install --no-cache-dir -r \(relative)")
        } else {
            fiber.packageManager = "pip"
            fiber.setup.append("pip install --no-cache-dir -e .")
        }
        if all.range(of: #"(?i)psycopg2(?!-binary)"#, options: .regularExpression) != nil && !Self.mentions(all, "psycopg2-binary") {
            fiber.systemPackages += ["build-essential", "libpq-dev"]
        }
        if Self.mentions(all, "mysqlclient") { fiber.systemPackages += ["build-essential", "default-libmysqlclient-dev", "pkg-config"] }
        for (package, kit) in Self.pythonKits where fiber.kits[kit] == nil && Self.mentions(all, package) {
            fiber.kits[kit] = "dépendance \(cite(package))"
        }
        // Django : moteur de base de données écrit dans settings.py.
        if fiber.framework == "Django" {
            let settings = stock.files { $0 == "settings.py" || $0 == "base.py" }.filter { folder == "." || $0.hasPrefix(folder + "/") }
            for file in settings.prefix(4) {
                guard let content = text(file) else { continue }
                if content.contains("django.db.backends.postgresql") { fiber.kits[.postgres] = "\(file) : django.db.backends.postgresql" }
                if content.contains("django.db.backends.mysql") { fiber.kits[.mysql] = "\(file) : django.db.backends.mysql" }
            }
        }
        return fiber
    }

    /// Fichier qui crée l'application (`app = FastAPI(`) : module à passer à uvicorn ou flask.
    func pythonApplication(_ folder: String, marker: String) -> (file: String, module: String, directory: String?)? {
        let candidates = ["main.py", "app.py", "server.py", "app/main.py", "app/__init__.py", "src/main.py", "src/app/main.py",
                          "api/main.py", "src/app.py", "app/app.py"]
        for candidate in candidates {
            let file = folder.joined(candidate)
            guard let content = text(file),
                  let range = content.range(of: #"(?m)^(\w+)\s*(:\s*\w+\s*)?=\s*"# + marker + #"\("#, options: .regularExpression) else { continue }
            let variable = String(content[range].prefix { $0 == "_" || $0.isLetter || $0.isNumber })
            var path = candidate
            var directory: String?
            if path.hasPrefix("src/") {
                directory = "src"
                path = String(path.dropFirst(4))
            }
            var module = String(path.dropLast(3)).replacingOccurrences(of: "/", with: ".")
            if module.hasSuffix(".__init__") { module = String(module.dropLast(".__init__".count)) }
            guard Self.isSafe(module), Self.isSafe(variable) else { return nil }
            return (file, "\(module):\(variable)", directory)
        }
        return nil
    }

    // MARK: Go

    static let goFrameworks: [(module: String, name: String, port: Int)] = [
        ("github.com/gin-gonic/gin", "Gin", 8080), ("github.com/labstack/echo", "Echo", 8080),
        ("github.com/gofiber/fiber", "Fiber", 3000), ("github.com/go-chi/chi", "chi", 8080), ("github.com/gorilla/mux", "Gorilla", 8080),
    ]
    static let goKits: [(module: String, kit: Kit)] = [
        ("github.com/jackc/pgx", .postgres), ("github.com/lib/pq", .postgres), ("gorm.io/driver/postgres", .postgres),
        ("github.com/go-sql-driver/mysql", .mysql), ("gorm.io/driver/mysql", .mysql),
        ("go.mongodb.org/mongo-driver", .mongo),
        ("github.com/redis/go-redis", .redis), ("github.com/go-redis/redis", .redis), ("github.com/gomodule/redigo", .redis),
        ("github.com/rabbitmq/amqp091-go", .rabbitmq), ("github.com/streadway/amqp", .rabbitmq),
        ("github.com/segmentio/kafka-go", .kafka), ("github.com/IBM/sarama", .kafka), ("github.com/Shopify/sarama", .kafka),
        ("github.com/confluentinc/confluent-kafka-go", .kafka),
        ("github.com/elastic/go-elasticsearch", .elasticsearch), ("github.com/olivere/elastic", .elasticsearch),
        ("github.com/opensearch-project/opensearch-go", .opensearch), ("github.com/minio/minio-go", .minio),
    ]

    /// Un service par point d'entrée : `main.go` du module, ou `cmd/<nom>/main.go`.
    func go(_ folder: String) -> [Fiber] {
        let manifest = folder.joined("go.mod")
        guard let module = text(manifest) else { return [] }
        let version = module.range(of: #"(?m)^go\s+[0-9]+\.[0-9]+"#, options: .regularExpression).flatMap { Self.version(String(module[$0]), minor: true) } ?? "1.23"
        var base = Fiber(language: .go, folder: folder, name: name(of: folder), manifest: manifest, image: "golang:\(version)", context: folder)
        base.packageManager = "go modules"
        if let framework = Self.goFrameworks.first(where: { module.contains($0.module) }) {
            base.framework = framework.name
            base.port = framework.port
            base.evidence.append("\(manifest) : \(framework.module)")
        }
        for (path, kit) in Self.goKits where base.kits[kit] == nil && module.contains(path) {
            base.kits[kit] = "dépendance \(path) (\(manifest))"
        }
        let prefix = folder == "." ? "" : folder + "/"
        var entries: [(name: String, path: String)] = []
        if stock.exists(folder.joined("main.go")) { entries.append((base.name, ".")) }
        for file in stock.files(where: { $0 == "main.go" }) where file.hasPrefix(prefix + "cmd/") {
            let parts = file.dropFirst(prefix.count).split(separator: "/")
            if parts.count == 3 { entries.append((String(parts[1]), "./cmd/\(parts[1])")) }
        }
        guard !entries.isEmpty else {
            base.library = "module Go sans package main (main.go, cmd/*/main.go)"
            return [base]
        }
        return entries.filter { Self.isSafe($0.name) && Self.isSafe($0.path) }.map { entry in
            var fiber = base
            fiber.name = entry.name
            fiber.evidence.append(entry.path == "." ? "\(folder.joined("main.go"))" : "\(prefix)cmd/\(entry.name)/main.go")
            // Plusieurs points d'entrée : seuls ceux qui ressemblent à un serveur reçoivent un port.
            let server = entries.count == 1 || ["api", "server", "web", "http", "gateway", "app"].contains { entry.name.lowercased().contains($0) }
            fiber.port = server ? (base.port ?? 8080) : nil
            fiber.setup = ["go mod download", "go build -o /usr/local/bin/\(entry.name) \(entry.path)"]
            fiber.command = [entry.name]
            if let port = fiber.port { fiber.env["PORT"] = String(port) }
            return fiber
        }
    }

    // MARK: Ruby

    func ruby(_ folder: String) -> Fiber? {
        let manifest = folder.joined("Gemfile")
        guard let gemfile = text(manifest) else { return nil }
        func gem(_ name: String) -> Bool {
            gemfile.range(of: #"(?m)^\s*gem\s+['"]"# + NSRegularExpression.escapedPattern(for: name) + #"['"]"#, options: .regularExpression) != nil
        }
        var fiber = Fiber(language: .ruby, folder: folder, name: name(of: folder), manifest: manifest, image: "ruby:3.3-slim", context: folder)
        fiber.packageManager = "bundler"
        if gem("rails") {
            fiber.framework = "Rails"
            fiber.port = 3000
            fiber.command = stock.exists(folder.joined("bin/rails"))
                ? ["bin/rails", "server", "-b", "0.0.0.0", "-p", "3000"] : ["bundle", "exec", "rails", "server", "-b", "0.0.0.0", "-p", "3000"]
            fiber.evidence.append("\(manifest) : gem rails")
        } else if gem("sinatra") || stock.exists(folder.joined("config.ru")) {
            fiber.framework = gem("sinatra") ? "Sinatra" : "Rack"
            fiber.port = 9292
            fiber.command = ["bundle", "exec", "rackup", "-o", "0.0.0.0", "-p", "9292"]
            fiber.evidence.append(gem("sinatra") ? "\(manifest) : gem sinatra" : folder.joined("config.ru"))
        } else {
            fiber.library = "gem Ruby sans application web (Rails, Sinatra, config.ru)"
            return fiber
        }
        let declared = text(folder.joined(".ruby-version")) ?? gemfile.range(of: #"(?m)^ruby\s+['"][0-9.]+"#, options: .regularExpression).map { String(gemfile[$0]) }
        if let version = Self.version(declared, minor: true) { fiber.image = "ruby:\(version)-slim" }
        fiber.systemPackages = ["build-essential", "git", "libyaml-dev", "pkg-config"]
        if gem("pg") { fiber.systemPackages.append("libpq-dev") }
        if gem("mysql2") { fiber.systemPackages.append("default-libmysqlclient-dev") }
        fiber.setup = ["bundle install"]
        fiber.env = ["PORT": String(fiber.port ?? 3000)]
        let kits: [(String, Kit)] = [("pg", .postgres), ("mysql2", .mysql), ("mongoid", .mongo), ("redis", .redis), ("sidekiq", .redis),
                                     ("resque", .redis), ("bunny", .rabbitmq), ("sneakers", .rabbitmq), ("ruby-kafka", .kafka),
                                     ("rdkafka", .kafka), ("karafka", .kafka), ("elasticsearch", .elasticsearch),
                                     ("searchkick", .elasticsearch), ("opensearch-ruby", .opensearch)]
        for (name, kit) in kits where fiber.kits[kit] == nil && gem(name) { fiber.kits[kit] = "gem \(name) (\(manifest))" }
        return fiber
    }

    // MARK: PHP

    func php(_ folder: String) -> Fiber? {
        let manifest = folder.joined("composer.json")
        guard let composer = json(manifest) else { return nil }
        var require: [String: String] = [:]
        for section in ["require", "require-dev"] {
            for (name, value) in composer[section]?.objectValue ?? [:] { require[name] = value.stringValue ?? "" }
        }
        var fiber = Fiber(language: .php, folder: folder, name: name(of: folder), manifest: manifest, image: "php:8.3-cli", context: folder)
        fiber.packageManager = "composer"
        fiber.port = 8000
        if require["laravel/framework"] != nil {
            fiber.framework = "Laravel"
            fiber.command = ["php", "artisan", "serve", "--host=0.0.0.0", "--port=8000"]
            fiber.evidence.append("\(manifest) : laravel/framework")
        } else if require["symfony/framework-bundle"] != nil || require["slim/slim"] != nil {
            fiber.framework = require["slim/slim"] != nil ? "Slim" : "Symfony"
            fiber.command = ["php", "-S", "0.0.0.0:8000", "-t", "public"]
            fiber.evidence.append("\(manifest) : \(require["slim/slim"] != nil ? "slim/slim" : "symfony/framework-bundle")")
        } else if stock.exists(folder.joined("public/index.php")) || stock.exists(folder.joined("index.php")) {
            fiber.command = ["php", "-S", "0.0.0.0:8000", "-t", stock.exists(folder.joined("public/index.php")) ? "public" : "."]
            fiber.evidence.append(stock.exists(folder.joined("public/index.php")) ? folder.joined("public/index.php") : folder.joined("index.php"))
        } else {
            fiber.library = "paquet Composer sans point d'entrée web"
            return fiber
        }
        if let version = Self.version(require["php"], minor: true) { fiber.image = "php:\(version)-cli" }
        // Extensions PDO selon la base annoncée (.env.example de Laravel, dépendances).
        let example = text(folder.joined(".env.example")) ?? ""
        var extensions = ["zip"]
        var packages = ["git", "unzip", "libzip-dev"]
        if example.contains("DB_CONNECTION=pgsql") || require["doctrine/dbal"] != nil && example.contains("postgres") {
            extensions.append("pdo_pgsql")
            packages.append("libpq-dev")
            fiber.kits[.postgres] = "\(folder.joined(".env.example")) : DB_CONNECTION=pgsql"
        } else if example.contains("DB_CONNECTION=mysql") || example.contains("DB_CONNECTION=mariadb") {
            extensions.append("pdo_mysql")
            fiber.kits[.mysql] = "\(folder.joined(".env.example")) : DB_CONNECTION=mysql"
        }
        fiber.systemPackages = packages
        fiber.prelude = ["COPY --from=composer:2 /usr/bin/composer /usr/bin/composer",
                         "RUN docker-php-ext-install \(extensions.joined(separator: " "))"]
        fiber.setup = ["composer install --no-interaction --prefer-dist"]
        fiber.env = ["PORT": "8000"]
        let kits: [(String, Kit)] = [("predis/predis", .redis), ("php-amqplib/php-amqplib", .rabbitmq), ("mongodb/mongodb", .mongo),
                                     ("elasticsearch/elasticsearch", .elasticsearch), ("opensearch-project/opensearch-php", .opensearch)]
        for (name, kit) in kits where fiber.kits[kit] == nil && require[name] != nil { fiber.kits[kit] = "dépendance \(name) (\(manifest))" }
        return fiber
    }

    // MARK: Java

    func java(_ folder: String) -> Fiber? {
        let maven = text(folder.joined("pom.xml"))
        let gradleFile = [folder.joined("build.gradle.kts"), folder.joined("build.gradle")].first { stock.exists($0) }
        let gradle = gradleFile.flatMap { text($0) }
        guard let build = maven ?? gradle else { return nil }
        let manifest = maven != nil ? folder.joined("pom.xml") : gradleFile!
        var fiber = Fiber(language: .java, folder: folder, name: name(of: folder), manifest: manifest, image: "", context: folder)
        if let maven, maven.contains("<packaging>pom</packaging>") {
            fiber.library = "projet Maven parent (modules)"
            return fiber
        }
        let version = (maven.flatMap { text in
            text.range(of: #"<(java\.version|maven\.compiler\.release|maven\.compiler\.source)>[0-9]+"#, options: .regularExpression)
                .flatMap { Self.version(String(text[$0].split(separator: ">").last ?? "")) }
        } ?? gradle.flatMap { text in
            text.range(of: #"(JavaLanguageVersion\.of\(|VERSION_|sourceCompatibility\s*=\s*['"]?)[0-9]+"#, options: .regularExpression)
                .flatMap { Self.version(String(text[$0].split(whereSeparator: { "(_='\" ".contains($0) }).last ?? "")) }
        }) ?? "21"
        if build.contains("spring-boot") || build.contains("org.springframework.boot") {
            fiber.framework = "Spring Boot"
            fiber.command = maven != nil ? ["mvn", "-q", "spring-boot:run"] : ["gradle", "bootRun", "--no-daemon"]
            fiber.evidence.append("\(manifest) : spring-boot")
        } else if build.contains("io.quarkus") {
            fiber.framework = "Quarkus"
            fiber.command = maven != nil ? ["mvn", "quarkus:dev", "-Dquarkus.http.host=0.0.0.0"] : ["gradle", "quarkusDev", "--no-daemon"]
            fiber.evidence.append("\(manifest) : io.quarkus")
        } else {
            fiber.library = "projet Java sans framework web reconnu (Spring Boot, Quarkus)"
            return fiber
        }
        fiber.packageManager = maven != nil ? "maven" : "gradle"
        fiber.image = maven != nil ? "maven:3.9-eclipse-temurin-\(version)" : "gradle:8-jdk\(version)"
        fiber.setup = maven != nil ? ["mvn -q -DskipTests dependency:go-offline || true"] : ["gradle --no-daemon dependencies > /dev/null || true"]
        fiber.port = 8080
        for properties in ["src/main/resources/application.properties", "src/main/resources/application.yml", "src/main/resources/application.yaml"] {
            guard let content = text(folder.joined(properties)) else { continue }
            let pattern = properties.hasSuffix(".properties") ? #"(?m)^server\.port\s*[=:]\s*[0-9]+"# : #"(?m)^server:\s*\n\s+port:\s*[0-9]+"#
            if let range = content.range(of: pattern, options: .regularExpression),
               let port = Int(String(content[range].reversed().prefix { $0.isNumber }.reversed())) {
                fiber.port = port
                fiber.defaultPort = false
                fiber.evidence.append("\(folder.joined(properties)) : server.port \(port)")
            }
        }
        fiber.env = ["SERVER_PORT": String(fiber.port ?? 8080)]
        let kits: [(String, Kit)] = [("org.postgresql", .postgres), ("mysql-connector", .mysql), ("spring-boot-starter-data-mongodb", .mongo),
                                     ("spring-boot-starter-data-redis", .redis), ("jedis", .redis), ("spring-boot-starter-amqp", .rabbitmq),
                                     ("spring-kafka", .kafka), ("kafka-clients", .kafka), ("spring-boot-starter-data-elasticsearch", .elasticsearch),
                                     ("elasticsearch-java", .elasticsearch), ("opensearch-java", .opensearch), ("io.minio", .minio)]
        for (name, kit) in kits where fiber.kits[kit] == nil && build.contains(name) { fiber.kits[kit] = "dépendance \(name) (\(manifest))" }
        return fiber
    }

    // MARK: Rust

    func rust(_ folder: String) -> Fiber? {
        let manifest = folder.joined("Cargo.toml")
        guard let cargo = text(manifest) else { return nil }
        var fiber = Fiber(language: .rust, folder: folder, name: name(of: folder), manifest: manifest, image: "rust:1-slim", context: folder)
        fiber.packageManager = "cargo"
        let hasPackage = cargo.range(of: #"(?m)^\[package\]"#, options: .regularExpression) != nil
        guard hasPackage, stock.exists(folder.joined("src/main.rs")) || cargo.contains("[[bin]]") else {
            fiber.library = hasPackage ? "crate Rust sans binaire (src/main.rs)" : "espace de travail Cargo"
            return fiber
        }
        let frameworks: [(String, String, Int)] = [("actix-web", "Actix Web", 8080), ("axum", "Axum", 3000), ("rocket", "Rocket", 8000),
                                                   ("warp", "warp", 3030), ("poem", "Poem", 3000)]
        let dependency = { (name: String) in cargo.range(of: #"(?m)^\s*"# + NSRegularExpression.escapedPattern(for: name) + #"\s*="#, options: .regularExpression) != nil }
        if let framework = frameworks.first(where: { dependency($0.0) }) {
            fiber.framework = framework.1
            fiber.port = framework.2
            fiber.evidence.append("\(manifest) : \(framework.0)")
        } else {
            fiber.port = 8080
            fiber.evidence.append(folder.joined("src/main.rs"))
        }
        // Membre d'un espace de travail Cargo : on construit depuis la racine qui porte Cargo.lock.
        var context = folder
        while context != ".", !stock.exists(context.joined("Cargo.lock")) { context = context.folder }
        fiber.context = stock.exists(context.joined("Cargo.lock")) ? context : folder
        let package = cargo.range(of: #"(?m)^name\s*=\s*"[A-Za-z0-9_-]+""#, options: .regularExpression)
            .map { String(cargo[$0].split(separator: "\"")[1]) } ?? fiber.name
        fiber.systemPackages = ["pkg-config", "libssl-dev"]
        fiber.setup = fiber.context == folder ? ["cargo build"] : ["cargo build -p \(package)"]
        fiber.command = fiber.context == folder ? ["cargo", "run"] : ["cargo", "run", "-p", package]
        fiber.env = ["PORT": String(fiber.port ?? 8080)]
        let postgres = cargo.contains("tokio-postgres") || cargo.range(of: #"(sqlx|diesel)[^\n]*postgres"#, options: .regularExpression) != nil
        if postgres { fiber.kits[.postgres] = "dépendance postgres (\(manifest))" }
        if dependency("mysql_async") || cargo.range(of: #"sqlx[^\n]*mysql"#, options: .regularExpression) != nil { fiber.kits[.mysql] = "dépendance mysql (\(manifest))" }
        let kits: [(String, Kit)] = [("mongodb", .mongo), ("redis", .redis), ("lapin", .rabbitmq), ("rdkafka", .kafka),
                                     ("elasticsearch", .elasticsearch), ("opensearch", .opensearch)]
        for (name, kit) in kits where fiber.kits[kit] == nil && dependency(name) { fiber.kits[kit] = "dépendance \(name) (\(manifest))" }
        return fiber
    }
}
