import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPrecrease
import OrigamiPress

/// Préparation commune à la CLI et au serveur MCP d'un bac à sable : sources de remplacement
/// (`--service`), bac à sable partiel (`--only`), secrets de développement et reprise d'un `.env`.
enum SandboxSupport {
    /// Demande d'un bac à sable, telle que la CLI ou un agent la formule.
    struct Request {
        /// Service → dossier ou référence Git locale.
        var services: [String: String] = [:]
        var only: [String] = []
        var devSecrets = false
        /// Fichier `.env` dont reprendre les valeurs (pour ce bac à sable seulement).
        var secretsFrom: String?
        /// Demande d'un agent (MCP) : règles plus strictes sur les dossiers et les fichiers.
        var agent = false
    }

    struct Prepared {
        let pattern: CreasePattern
        let sources: any SourceDesk
        let options: SandboxOptions
    }

    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// `svc=valeur` répétables → dictionnaire (une seule valeur par service).
    static func assignments(_ values: [String], option: String) throws -> [String: String] {
        var result: [String: String] = [:]
        for value in values {
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                throw SandboxProblem(.invalidOption, "\(option) attend <service>=<valeur> : « \(value) ».")
            }
            guard result[parts[0]] == nil else { throw SandboxProblem(.invalidOption, "\(option) : « \(parts[0]) » donné deux fois.") }
            result[parts[0]] = parts[1]
        }
        return result
    }

    static func prepare(_ origamist: Origamist, _ sheet: Sheet, ref: String, _ request: Request) throws -> Prepared {
        let pattern: CreasePattern
        do {
            pattern = try origamist.pattern(at: ref, in: sheet)
        } catch {
            throw SandboxProblem(.refNotFound, "Référence « \(ref) » introuvable dans le projet \(sheet.name) (branche, tag ou commit).",
                                 fix: ["origami branch list -p \(sheet.name)"])
        }
        do {
            let desk = try ReamDesk.forProject(origamist, sheet)
            var overrides: [String: SourceOverride] = [:]
            for (service, value) in request.services.sorted(by: { $0.key < $1.key }) {
                guard let facet = pattern.facets.first(where: { $0.kind == .container && $0.name == service }),
                      let recipe = try BuildRecipe(spec: facet.spec) else {
                    let built = pattern.facets.filter { $0.kind == .container && ((try? BuildRecipe(spec: $0.spec)) ?? nil) != nil }.map(\.name)
                    throw SandboxProblem(.invalidService, "« \(service) » n'est pas un service construit depuis un dépôt.",
                                         details: built.sorted(), fix: ["--service parmi : \(built.sorted().joined(separator: ", "))"])
                }
                let override = try desk.sourceOverride(service: service, recipe: recipe, value: value, home: home,
                                                       directory: request.agent ? nil : FileManager.default.currentDirectoryPath)
                // Un agent ne choisit qu'un worktree du dépôt même du service : jamais un dossier
                // quelconque du Mac, dont une construction (`COPY .`) recopierait le contenu.
                if request.agent, case .folder(let path) = override, !ReamDesk.sharesRepository(path, with: try desk.ream(recipe.repository)) {
                    throw SandboxProblem(.invalidFolder, "Dossier refusé pour \(service) : un agent ne peut donner qu'un worktree du dépôt du service.",
                                         fix: ["git worktree add <dossier> <branche> (dans le dépôt du service)"])
                }
                overrides[service] = override
            }
            var imported: [String: String] = [:]
            if let file = request.secretsFrom {
                let narrowed = try Sandboxes.narrow(pattern, to: request.only)
                imported = SandboxOptions.imported(from: try dotenv(file, agent: request.agent), for: narrowed)
            }
            return Prepared(pattern: pattern,
                            sources: overrides.isEmpty ? desk : OverlaySourceDesk(base: desk, overrides: overrides),
                            options: SandboxOptions(only: request.only, devSecrets: request.devSecrets, importedSecrets: imported))
        } catch {
            throw SandboxProblem.classify(error, project: sheet.name, ref: ref, pattern: pattern)
        }
    }

    /// Variables d'un fichier `.env`. Pour un agent : un fichier ordinaire sous le dossier personnel
    /// (liens résolus, sans `..`) ; ses valeurs ne lui sont jamais renvoyées.
    static func dotenv(_ file: String, agent: Bool) throws -> [String: String] {
        let expanded = (file as NSString).expandingTildeInPath
        let refused = SandboxProblem(.invalidOption, "Fichier .env refusé : \(file) (fichier existant sous le dossier personnel attendu).")
        if agent {
            guard expanded.hasPrefix("/"), !expanded.split(separator: "/").contains("..") else { throw refused }
            let real = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
            let realHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard real.hasPrefix(realHome + "/"), FileManager.default.fileExists(atPath: real, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { throw refused }
        }
        guard let text = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            throw SandboxProblem(.invalidOption, "Fichier .env illisible : \(file).")
        }
        return Dictionary(Dotenv(parsing: text).entries.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    // MARK: Expurgation et en-têtes

    /// Un bac à sable en marche, son projet et la configuration de sa référence.
    struct Located {
        let info: SandboxInfo
        let sheet: Sheet
        let pattern: CreasePattern
    }

    static func locate(_ origamist: Origamist, _ sandboxes: Sandboxes, _ id: String) async throws -> Located {
        var found = try await sandboxes.info(id.uppercased())
        if found == nil { found = try await sandboxes.info(id) }
        guard let info = found, !info.project.isEmpty else {
            throw SandboxProblem(.sandboxNotFound, "Bac à sable introuvable : \(id).", fix: ["origami sandbox list"])
        }
        let sheet = try origamist.sheet(named: info.project)
        return Located(info: info, sheet: sheet, pattern: try origamist.pattern(at: info.ref, in: sheet))
    }

    /// Valeurs secrètes portées par les conteneurs du bac à sable : variables d'environnement et
    /// arguments qui référencent un secret dans la configuration, relus dans les conteneurs eux-mêmes
    /// (sans lire le trousseau). Toutes sont retirées des sorties.
    static func secretValues(_ engine: any ContainerEngine, _ located: Located) async throws -> Set<String> {
        var values = Set<String>()
        let facets = Dictionary(located.pattern.facets.filter { $0.kind == .container }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for service in located.info.services {
            guard let facet = facets[service.name], let spec = facet.spec.objectValue else { continue }
            let config = try await engine.inspect(container: service.container).objectValue?["Config"]?.objectValue ?? [:]
            let secretVariables = Set((spec["env"]?.objectValue ?? [:]).filter { ($0.value.stringValue ?? "").contains("secret:") }.keys)
            for entry in (config["Env"]?.arrayValue ?? []).compactMap(\.stringValue) {
                let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2, secretVariables.contains(parts[0]), !parts[1].isEmpty { values.insert(parts[1]) }
            }
            for (field, key) in [("command", "Cmd"), ("entrypoint", "Entrypoint")] {
                let declared = spec[field]?.arrayValue ?? []
                let resolved = (config[key]?.arrayValue ?? []).compactMap(\.stringValue)
                for (index, argument) in declared.enumerated() where (argument.stringValue ?? "").contains("secret:") && index < resolved.count {
                    values.insert(resolved[index])
                }
            }
        }
        return values
    }

    /// Valeur d'un secret désigné pour un en-tête (`--secret-header h=<secret>`) : seulement un secret
    /// référencé par la configuration du bac à sable ; relu dans le conteneur qui le reçoit en variable,
    /// sinon dans le trousseau. Les valeurs propres au bac à sable sont lues par `Sandboxes.http`.
    static func headerSecret(_ name: String, _ engine: any ContainerEngine, _ located: Located, _ sandboxes: Sandboxes) async throws -> String? {
        guard SecretImport.references(in: [located.pattern])[name] != nil else {
            throw SandboxProblem(.invalidOption, "Le secret « \(name) » n'est pas utilisé par la configuration du bac à sable.")
        }
        if let own = sandboxes.vault.read(located.info.id)[name] { return own }
        for facet in located.pattern.facets where facet.kind == .container {
            for (variable, value) in facet.spec.objectValue?["env"]?.objectValue ?? [:] where value.stringValue == "secret:\(name)" {
                guard let container = located.info.services.first(where: { $0.name == facet.name })?.container else { continue }
                let env = (try await engine.inspect(container: container)).objectValue?["Config"]?.objectValue?["Env"]?.arrayValue ?? []
                if let entry = env.compactMap(\.stringValue).first(where: { $0.hasPrefix(variable + "=") }) {
                    return String(entry.dropFirst(variable.count + 1))
                }
            }
        }
        return try KeychainSecretStore().value(project: PressPlan.dns(located.sheet.name), name: name)
    }

    /// Réponse JSON d'échec : `{"ok": false, "error": {kind, message, details, fix}}`.
    static func failure(_ problem: SandboxProblem) -> JSONValue {
        let error = (try? CanonicalJSON.decode(JSONValue.self, from: CanonicalJSON.encode(problem))) ?? .object(["message": .string(problem.message)])
        return .object(["ok": .bool(false), "error": error])
    }
}
