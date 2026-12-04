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
        /// Services ajoutés ou remplacés pour ce bac à sable seulement (nom → spec, au format de
        /// show_config, `dependsOn` compris). Rien n'est commité ; les secrets sont tous générés.
        var extraServices: [String: JSONValue] = [:]
        /// Valeurs de secrets pour ce bac à sable seulement (nom → valeur) : la configuration de la
        /// pile attend parfois une valeur précise (mot de passe écrit dans un fichier du dépôt).
        var secretValues: [String: String] = [:]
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
        return try prepare(origamist, sheet, ref: ref, base: pattern, request)
    }

    /// Même chose à partir d'une configuration donnée : celle d'un bac à sable en marche (mise à jour).
    static func prepare(_ origamist: Origamist, _ sheet: Sheet, ref: String, base: CreasePattern, _ request: Request) throws -> Prepared {
        var pattern = base
        if !request.extraServices.isEmpty {
            pattern = try withExtraServices(pattern, request.extraServices, kind: sheet.kind)
        }
        do {
            var desk = try ReamDesk.forProject(origamist, sheet)
            // Dépôt d'un service pas encore cloné (service ajouté, nouveau dépôt) : cloné à côté des autres.
            let missing = Set(pattern.facets.compactMap { ((try? BuildRecipe(spec: $0.spec)) ?? nil)?.repository })
                .filter { name in !desk.reams.contains { $0.name == name } }
            if !missing.isEmpty {
                desk = try ReamDesk.cloneMissing(missing.sorted(), desk: desk, origamist: origamist, sheet: sheet, persist: !request.agent)
            }
            var overrides: [String: SourceOverride] = [:]
            for (service, value) in request.services.sorted(by: { $0.key < $1.key }) {
                guard let facet = pattern.facets.first(where: { $0.kind == .container && $0.name == service }),
                      let recipe = try BuildRecipe(spec: facet.spec) else {
                    let built = pattern.facets.filter { $0.kind == .container && ((try? BuildRecipe(spec: $0.spec)) ?? nil) != nil }.map(\.name)
                    throw SandboxProblem(.invalidService, "« \(service) » n'est pas un service construit depuis un dépôt.",
                                         details: built.sorted(), fix: ["--service parmi : \(built.sorted().joined(separator: ", "))",
                                                                        "service absent de la configuration : extraServices (bac à sable seulement, secrets générés)"])
                }
                let override = try desk.sourceOverride(service: service, recipe: recipe, value: value, home: home,
                                                       directory: request.agent ? nil : FileManager.default.currentDirectoryPath)
                // Un agent ne choisit qu'un worktree du dépôt même du service : jamais un dossier
                // quelconque du Mac, dont une construction (`COPY .`) recopierait le contenu.
                if request.agent, case .folder(let path) = override {
                    let ream = try desk.ream(recipe.repository)
                    if !ReamDesk.sharesRepository(path, with: ream) {
                        // Le dépôt du service est le clone d'Origami, pas une copie de travail ailleurs sur le
                        // Mac (même si elle a le même remote) : donner son chemin et les deux façons de s'y ramener.
                        throw SandboxProblem(.invalidFolder,
                                             "Dossier refusé pour \(service) : un agent ne peut donner qu'un worktree du clone Origami du service (\(ream.path)), pas une autre copie du dépôt.",
                                             details: ["clone Origami de \(service) : \(ream.path)", "dossier donné : \(path)"],
                                             fix: ["git -C \(ream.path) fetch \(path) <branche>:<branche>   puis services: {\"\(service)\": \"<branche>\"} (ref locale)",
                                                   "git -C \(ream.path) worktree add <dossier> <branche>   puis services: {\"\(service)\": \"<dossier>\"}"])
                    }
                }
                overrides[service] = override
            }
            // Valeurs de développement de la configuration, puis celles données pour ce bac à sable.
            var imported = Sandboxes.devValues(pattern).merging(request.secretValues) { _, given in given }
            if let file = request.secretsFrom {
                let narrowed = try Sandboxes.narrow(pattern, to: request.only)
                imported.merge(SandboxOptions.imported(from: try dotenv(file, agent: request.agent), for: narrowed)) { _, file in file }
            }
            return Prepared(pattern: pattern,
                            sources: overrides.isEmpty ? desk : OverlaySourceDesk(base: desk, overrides: overrides),
                            // Un agent : toujours isolé, tout est généré et le trousseau n'est jamais lu,
                            // même s'il construit son propre code (`services`) sans demander devSecrets.
                            // Services ajoutés : leurs secrets ne viennent jamais du trousseau.
                            options: SandboxOptions(only: request.only,
                                                   devSecrets: request.devSecrets || request.agent || !request.extraServices.isEmpty,
                                                   importedSecrets: imported, isolated: request.agent || !request.extraServices.isEmpty))
        } catch {
            throw SandboxProblem.classify(error, project: sheet.name, ref: ref, pattern: pattern)
        }
    }

    /// Configuration du bac à sable : la référence, plus les services ajoutés ou remplacés. Un service
    /// ajouté ne monte aucun dossier du Mac ; un service remplacé garde au plus les dossiers que la
    /// configuration lui donnait déjà (un agent ne peut rien y lire de plus).
    static func withExtraServices(_ pattern: CreasePattern, _ extra: [String: JSONValue], kind: EnvironmentKind) throws -> CreasePattern {
        var sketch = pattern.sketch()
        for (name, value) in extra.sorted(by: { $0.key < $1.key }) {
            guard Naming.isValidResourceName(name), var spec = value.objectValue else {
                throw SandboxProblem(.invalidService, "extraServices.\(name) : nom de service et objet spec attendus (format de show_config).")
            }
            let dependsOn = spec.removeValue(forKey: "dependsOn")?.arrayValue?.compactMap(\.stringValue)
            let existing = sketch.facets.firstIndex { $0.kind == .container && $0.name == name }
            let allowed = Set(existing.flatMap { sketch.facets[$0].spec?.objectValue?["mounts"]?.objectValue }?
                .compactMap { destination, mount in Mount(mount).map { "\(destination)\u{0}\($0)" } } ?? [])
            for (destination, mount) in spec["mounts"]?.objectValue ?? [:] {
                if case .bind? = Mount(mount), !allowed.contains("\(destination)\u{0}\(Mount(mount)!)") {
                    throw SandboxProblem(.invalidFolder, "extraServices.\(name) : un service ajouté ne monte pas de dossier du Mac (\(destination)).",
                                         fix: ["retirer ce montage, ou garder exactement celui que la configuration donne déjà à \(name)"])
                }
            }
            let facet = FacetSketch(id: existing.flatMap { sketch.facets[$0].id }, kind: .container, name: name, spec: .object(spec),
                                    dependsOn: dependsOn ?? existing.flatMap { sketch.facets[$0].dependsOn })
            if let existing { sketch.facets[existing] = facet } else { sketch.facets.append(facet) }
        }
        do {
            return try sketch.crease(kind: kind, previous: pattern)
        } catch {
            throw SandboxProblem(.invalidService, "extraServices : configuration refusée (\(error.localizedDescription)).")
        }
    }

    /// Variables d'un fichier `.env`, pour un humain seulement (CLI) : un agent ne reprend jamais de
    /// valeur d'un fichier du Mac. Le fichier est lu depuis son chemin réel, ouvert sans suivre de
    /// lien (`O_NOFOLLOW`) et vérifié sur le descripteur même (`fstat`) : pas de substitution entre
    /// le contrôle et la lecture.
    static func dotenv(_ file: String, agent: Bool) throws -> [String: String] {
        guard !agent else {
            throw SandboxProblem(.accessDenied, "Refusé : un agent ne reprend pas de secrets d'un fichier .env.",
                                 fix: ["un humain peut lancer : origami sandbox up <réf> -p <projet> --secrets-from <.env>",
                                       "ou devSecrets: true (tous les secrets générés)"])
        }
        let expanded = (file as NSString).expandingTildeInPath
        let real = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let unreadable = SandboxProblem(.invalidOption, "Fichier .env illisible : \(file) (fichier ordinaire attendu).")
        let descriptor = open(real, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG, status.st_size <= 1 << 20,
              let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { throw unreadable }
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
    /// référencé par la configuration du bac à sable, et seulement s'il est propre au bac à sable
    /// (généré ou repris, voir `SandboxVault`). Le trousseau n'est jamais lu ici.
    static func headerSecret(_ name: String, _ located: Located, _ sandboxes: Sandboxes) throws -> String {
        guard SecretImport.references(in: [located.pattern])[name] != nil else {
            throw SandboxProblem(.invalidOption, "Le secret « \(name) » n'est pas utilisé par la configuration du bac à sable.")
        }
        guard let own = sandboxes.vault.read(located.info.id)[name] else {
            throw SandboxProblem(.invalidOption, "Le secret « \(name) » n'est pas propre au bac à sable (il vient du trousseau).",
                                 fix: ["--internal (valeur lue par Origami dans la variable INTERNAL_SECRET ou INTERNAL_API_SECRET du service)",
                                       "recréer le bac à sable avec --dev-secrets"])
        }
        return own
    }

    /// Réponse JSON d'échec : `{"ok": false, "error": {kind, message, details, fix}}`.
    static func failure(_ problem: SandboxProblem) -> JSONValue {
        let error = (try? CanonicalJSON.decode(JSONValue.self, from: CanonicalJSON.encode(problem))) ?? .object(["message": .string(problem.message)])
        return .object(["ok": .bool(false), "error": error])
    }
}
