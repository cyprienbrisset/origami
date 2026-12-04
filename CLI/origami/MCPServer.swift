import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiMerge
import OrigamiPress

/// `origami mcp` : serveur Model Context Protocol (JSON-RPC 2.0 sur stdin/stdout).
/// Il expose Origami comme une boîte à outils pour un agent IA : projets, branches, commits,
/// diff, branches en marche, bacs à sable pour les tests e2e, conteneurs, journaux, demandes de fusion.
///
/// Garde-fou : le serveur ne confirme jamais une opération sur une branche protégée ; un agent ne
/// peut pas fusionner dans une branche protégée (par exemple main) sans un humain.
struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serveur MCP (stdio) : Origami comme boîte à outils pour un agent IA."
    )

    @Option(name: .long, help: "Chemin du catalogue SQLite (ou ORIGAMI_PORTFOLIO).")
    var portfolio: String?

    func run() async throws {
        var workspace = Workspace()
        workspace.portfolio = portfolio
        // Tout ce que fait l'agent est signé « agent:<nom> » (ORIGAMI_ACTOR, sinon « mcp ») : visible
        // dans l'historique et l'audit, et jamais confondu avec un relecteur humain.
        // ORIGAMI_ACTOR=agent:claude et ORIGAMI_ACTOR=claude donnent tous deux « agent:claude ».
        var name = ProcessInfo.processInfo.environment["ORIGAMI_ACTOR"].map(Style.cleanLine)?.trimmingCharacters(in: .whitespaces) ?? ""
        while name.hasPrefix("agent:") { name = String(name.dropFirst("agent:".count)).trimmingCharacters(in: .whitespaces) }
        let server = MCPServer(origamist: try workspace.origamist(actor: "agent:" + (name.isEmpty ? "mcp" : name)))
        for try await line in FileHandle.standardInput.bytes.lines where !line.isEmpty {
            if let response = await server.handle(line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }
}

/// Erreur renvoyée à l'agent sous forme lisible.
struct ToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

final class MCPServer {
    static let protocolVersion = "2025-06-18"
    let origamist: Origamist

    init(origamist: Origamist) {
        self.origamist = origamist
    }

    // MARK: JSON-RPC

    func handle(_ line: String) async -> String? {
        guard let message = try? CanonicalJSON.decode(JSONValue.self, from: Data(line.utf8)).objectValue else {
            return encode(["jsonrpc": "2.0", "id": .null, "error": .object(["code": .number(-32700), "message": "JSON invalide"])])
        }
        let id = message["id"]
        let method = message["method"]?.stringValue ?? ""
        let params = message["params"]?.objectValue ?? [:]
        guard let id else { return nil } // notification (ex. notifications/initialized)

        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? Self.protocolVersion
            return reply(id, [
                "protocolVersion": .string(requested),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": "origami", "title": "Origami", "version": "0.1.0"]),
                "instructions": .string(Self.instructions),
            ])
        case "ping":
            return reply(id, [:])
        case "tools/list":
            return reply(id, ["tools": .array(Self.tools.map(\.descriptor))])
        case "tools/call":
            let name = params["name"]?.stringValue ?? ""
            let arguments = params["arguments"]?.objectValue ?? [:]
            do {
                let result = try await call(name, Arguments(arguments))
                return reply(id, ["content": .array([.object(["type": "text", "text": .string(result.description)])]), "isError": false])
            } catch let error as ToolError {
                return reply(id, ["content": .array([.object(["type": "text", "text": .string(error.message)])]), "isError": true])
            } catch {
                return reply(id, ["content": .array([.object(["type": "text", "text": .string(error.localizedDescription)])]), "isError": true])
            }
        default:
            return encode(["jsonrpc": "2.0", "id": id, "error": .object(["code": .number(-32601), "message": .string("méthode inconnue : \(method)")])])
        }
    }

    private func reply(_ id: JSONValue, _ result: [String: JSONValue]) -> String {
        encode(["jsonrpc": "2.0", "id": id, "result": .object(result)])
    }

    private func encode(_ object: [String: JSONValue]) -> String {
        (try? String(decoding: CanonicalJSON.encode(JSONValue.object(object)), as: UTF8.self)) ?? "{}"
    }

    static let instructions = """
        Origami fait tourner des environnements (conteneurs) sur ce Mac et les versionne comme du code : \
        projets, branches, commits de configuration, diff, demandes de fusion. Pour des tests e2e : \
        sandbox_create démarre une copie isolée d'une branche et renvoie les URL de ses services ; \
        lancez vos tests contre ces URL, puis sandbox_destroy. sandbox_check dit d'avance ce qui bloquerait \
        (secrets, références) ; tous ses secrets sont générés (le trousseau n'est jamais lu), services construit un service depuis un \
        worktree ou une branche locale, only réduit le bac à sable. sandbox_exec (migrations, seed) et sandbox_http \
        (en-têtes de confiance ajoutés par Origami) agissent seulement dans un bac à sable. Pour repartir de données connues entre deux \
        tests sur une branche en marche : snapshot_create une fois, puis snapshot_restore avant chaque test \
        (jamais sur une branche protégée). Les branches protégées (souvent main) \
        ne peuvent pas recevoir de fusion par ce serveur : ouvrez une demande de fusion et laissez un humain fusionner.
        """

    // MARK: Outils

    struct Tool {
        let name: String
        let description: String
        let properties: [String: JSONValue]
        let required: [String]

        var descriptor: JSONValue {
            .object([
                "name": .string(name),
                "description": .string(description),
                "inputSchema": .object([
                    "type": "object",
                    "properties": .object(properties),
                    "required": .array(required.map(JSONValue.string)),
                ]),
            ])
        }
    }

    static func string(_ description: String) -> JSONValue { .object(["type": "string", "description": .string(description)]) }
    static func integer(_ description: String) -> JSONValue { .object(["type": "integer", "description": .string(description)]) }
    static func strings(_ description: String) -> JSONValue {
        .object(["type": "array", "items": .object(["type": "string"]), "description": .string(description)])
    }

    static let project = string("Nom du projet")
    /// Paramètres communs à sandbox_create et sandbox_check.
    static let sandboxShape: [String: JSONValue] = [
        "project": project, "ref": string("Référence (défaut : branche active)"),
        "services": .object(["type": "object", "description": "Service → source à construire : chemin absolu d'un worktree du clone Origami du service (pas d'une autre copie du dépôt : l'erreur invalidFolder donne le chemin du clone), ou branche locale de ce clone (non poussée ; y amener la sienne avec git -C <clone> fetch <copie> <branche>:<branche>). Ex. {\"api\": \"/Users/moi/src/api-wt\"}"]),
        "only": strings("Seulement ces services, leurs dependsOn et les bases ou l'infrastructure qu'ils utilisent ; pas les autres services applicatifs qu'ils citent"),
        "devSecrets": .object(["type": "boolean", "description": "Toujours vrai pour un agent : tous les secrets sont générés et le trousseau n'est jamais lu (bac à sable isolé)"]),
        "secretsFrom": string("Refusé pour un agent : un humain peut lancer origami sandbox up … --secrets-from <.env>"),
        "secretValues": .object(["type": "object", "description": "Valeur de certains secrets pour ce bac à sable seulement (nom → valeur), au lieu d'une valeur générée : quand la pile attend une valeur précise (mot de passe écrit en clair dans un fichier du dépôt, ex. {\"kc-db-password\": \"admin\"}). Le trousseau n'est jamais lu."]),
        "extraServices": .object(["type": "object", "description": "Services ajoutés ou remplacés pour ce bac à sable seulement, rien n'est commité : nom → spec au format de show_config (image ou build, env, ports, mounts, healthcheck, dependsOn…). Les références secret: sont générées ; aucun dossier du Mac, sauf ceux que la configuration donne déjà au service remplacé. Le dépôt d'un build.source.repo inconnu est cloné à côté des autres. Ex. {\"ws-serv-credits\": {\"build\": {\"source\": {\"repo\": \"ws-serv-credits\"}}, \"env\": {\"API_SECRET\": \"secret:internal-api-secret\"}, \"dependsOn\": [\"postgres\"]}}"]),
    ]
    static let auditLimit = 200

    /// Volontairement absents : l'export et l'import de projets (un paquet importé écrit un
    /// historique arbitraire dans le catalogue ; un export écrit un fichier sur le Mac) et l'état
    /// du lien Git (il lit un dépôt local). Ces opérations restent réservées à un humain, par la CLI.
    /// La suppression d'un instantané de données aussi : elle détruit pour de bon des données figées,
    /// sans retour possible (`origami snapshot delete`).
    static let withheld: Set<String> = ["project_export", "project_import", "project_fork", "git_status", "snapshot_delete"]

    static let tools: [Tool] = [
        Tool(name: "engine_status", description: "État du moteur Origami (version, ressources).", properties: [:], required: []),
        Tool(name: "list_projects", description: "Lister les projets versionnés.", properties: [:], required: []),
        Tool(name: "create_project", description: "Créer un projet (branche main vide).",
             properties: ["name": string("Nom du projet (minuscules, chiffres, -)"), "kind": string("full (défaut) ou kubernetes")], required: ["name"]),
        Tool(name: "list_branches", description: "Lister les branches d'un projet, avec la branche active et celles en marche.",
             properties: ["project": project], required: ["project"]),
        Tool(name: "create_branch", description: "Créer une branche depuis une branche, un tag ou un commit (défaut : branche active).",
             properties: ["project": project, "name": string("Nom de la branche (ex. feature/auth)"), "from": string("Référence de départ")],
             required: ["project", "name"]),
        Tool(name: "show_config", description: "Configuration (services, ports, volumes…) d'une branche, d'un tag ou d'un commit, au format éditable.",
             properties: ["project": project, "ref": string("Référence")], required: ["project", "ref"]),
        Tool(name: "commit_config", description: "Enregistrer une nouvelle version de la configuration d'une branche (même format que show_config).",
             properties: ["project": project, "branch": string("Branche"), "config": .object(["type": "object", "description": "Configuration {\"facets\": [...]}"]),
                          "message": string("Ce qui change")],
             required: ["project", "branch", "config", "message"]),
        Tool(name: "diff", description: "Différences de configuration entre deux références.",
             properties: ["project": project, "from": string("Référence de départ"), "to": string("Référence d'arrivée")], required: ["project", "from", "to"]),
        Tool(name: "history", description: "Historique des commits d'une référence (défaut : branche active).",
             properties: ["project": project, "ref": string("Référence"), "limit": integer("Nombre maximal (défaut 20)")], required: ["project"]),
        Tool(name: "project_graph", description: "Schéma de connexion d'une configuration (lecture seule) : nœuds (Mac, services, bases, volumes, secrets) avec image ou build (dépôt, ref, SHA), ports et URL, limites de ressources ; arêtes typées (http, network avec variable et port, dependsOn, volume, secret) ; disposition en colonnes avec coordonnées.",
             properties: ["project": project, "ref": string("Référence (défaut : branche active)")], required: ["project"]),
        Tool(name: "list_tags", description: "Lister les tags d'un projet (versions marquées comme stables).",
             properties: ["project": project], required: ["project"]),
        Tool(name: "audit_log", description: "Dernières entrées du journal d'audit d'un projet (lecture seule), de la plus ancienne à la plus récente.",
             properties: ["project": project, "limit": integer("Nombre d'entrées (défaut 50, au plus \(auditLimit))")], required: ["project"]),
        Tool(name: "start_branches", description: "Démarrer des branches (services identiques partagés entre branches).",
             properties: ["project": project, "branches": strings("Branches à démarrer")], required: ["project", "branches"]),
        Tool(name: "stop_branches", description: "Arrêter des branches (toutes si la liste est vide).",
             properties: ["project": project, "branches": strings("Branches à arrêter")], required: ["project"]),
        Tool(name: "branch_sleep", description: "Endormir des branches en marche sans les arrêter : leurs conteneurs propres sont gelés (0 % de CPU), leur mémoire part en zram. Une connexion sur un port publié, branch_wake ou start_branches les réveille. Renvoie les conteneurs gelés.",
             properties: ["project": project, "branches": strings("Branches à endormir")], required: ["project", "branches"]),
        Tool(name: "branch_wake", description: "Réveiller des branches endormies (défaut : la branche active). Renvoie les conteneurs dégelés.",
             properties: ["project": project, "branches": strings("Branches à réveiller")], required: ["project"]),
        Tool(name: "snapshot_create", description: "Figer les données (volumes) d'une branche en marche, rattachées à son commit courant (instantané btrfs en lecture seule). Renvoie l'id court, le commit, les volumes figés et des notes.",
             properties: ["project": project, "branch": string("Branche en marche"), "message": string("Message (facultatif)")],
             required: ["project", "branch"]),
        Tool(name: "snapshot_list", description: "Lister les instantanés de données d'un projet (lecture seule), avec leur taille exclusive si le moteur répond.",
             properties: ["project": project], required: ["project"]),
        Tool(name: "snapshot_restore", description: "Remettre les données d'un instantané sur une branche (par exemple réinitialiser une base entre deux tests e2e), puis redémarrer ce qui tournait. Toujours refusé sur une branche protégée ; les volumes partagés avec d'autres branches ne sont pas touchés.",
             properties: ["project": project, "snapshot": string("Identifiant de l'instantané (préfixe), ou référence de son commit"),
                          "branch": string("Branche qui reçoit les données")],
             required: ["project", "snapshot", "branch"]),
        Tool(name: "branch_cost", description: "Coût des branches en marche d'un projet (lecture seule) : état (active, endormie), mémoire propre (coût marginal), part des services communs, mémoire compressée (zram), économisée (KSM), CPU ; ballon mémoire rendu à macOS.",
             properties: ["project": project], required: ["project"]),
        Tool(name: "sandbox_create", description: "Tests e2e : démarrer une copie isolée d'une référence (volumes neufs, ports libres). Renvoie l'id et les URL des services. En cas d'échec, une erreur structurée {ok: false, error: {kind, message, details, fix}} (kind : missingSecrets, accessDenied, refNotFound, invalidFolder, invalidService, buildFailed, startFailed, timeout…). Les valeurs secrètes ne sont jamais renvoyées.",
             properties: sandboxShape, required: ["project"]),
        Tool(name: "sandbox_update",
             description: "Changer un bac à sable en marche, sans le recréer : services ajoutés ou remplacés (extraServices, cumulés avec ceux déjà donnés), autres sources (services). Seuls les services changés sont reconstruits et recréés ; volumes, ports du Mac et secrets générés restent. Renvoie le même objet que sandbox_create.",
             properties: ["id": string("Identifiant du bac à sable"), "extraServices": sandboxShape["extraServices"]!, "services": sandboxShape["services"]!,
                          "secretValues": sandboxShape["secretValues"]!],
             required: ["id"]),
        Tool(name: "sandbox_restart", description: "Redémarrer un service d'un bac à sable.",
             properties: ["id": string("Identifiant du bac à sable"), "service": string("Service")], required: ["id", "service"]),
        Tool(name: "sandbox_check", description: "Lister tout ce qui bloquerait sandbox_create avec les mêmes paramètres (secrets absents ou refusés, références introuvables, dossiers invalides, images à construire), sans rien construire ni démarrer. Renvoie {ok, services, secrets (nom → keychain|imported|generated|missing|denied), builds, problems, notes}.",
             properties: sandboxShape, required: ["project"]),
        Tool(name: "sandbox_exec", description: "Exécuter une commande dans un service d'un bac à sable isolé créé par cet agent (devSecrets: true ; jamais ailleurs), sans shell : [\"sh\", \"-c\", \"…\"] pour en utiliser un. L'environnement du conteneur porte déjà ses secrets (migrations, seed, curl avec $INTERNAL_API_SECRET). Sortie bornée et expurgée des valeurs secrètes (•••). Renvoie {exitCode, stdout, stderr, truncated}.",
             properties: ["id": string("Identifiant du bac à sable"), "service": string("Service"),
                          "command": strings("Commande et arguments (sans shell)"), "timeout": integer("Délai maximal en secondes (défaut 120, au plus 600)")],
             required: ["id", "service", "command"]),
        Tool(name: "sandbox_http", description: "Appel HTTP vers un service d'un bac à sable isolé créé par cet agent (devSecrets: true), par son port publié. Origami ajoute lui-même les en-têtes de confiance : x-internal-secret avec internal: true (valeur de INTERNAL_SECRET ou INTERNAL_API_SECRET du service, ou secretHeader), et x-user-* depuis user. Renvoie {status, headers, body, truncated, url, added}, expurgés des valeurs secrètes.",
             properties: ["id": string("Identifiant du bac à sable"), "service": string("Service"),
                          "method": string("GET, POST, PUT, PATCH, DELETE, HEAD ou OPTIONS"), "path": string("Chemin, commençant par / (pas d'URL)"),
                          "headers": .object(["type": "object", "description": "En-têtes supplémentaires {nom: valeur}"]),
                          "body": string("Corps de la requête"),
                          "internal": .object(["type": "boolean", "description": "Ajouter l'en-tête interne (x-internal-secret)"]),
                          "secretHeader": string("En-tête interne et secret de la configuration dont il porte la valeur : « x-internal-secret=<nom du secret> »"),
                          "user": .object(["type": "object", "description": "Identité simulée : {id, roles: [..], org, …} → en-têtes x-user-*"]),
                          "port": integer("Port du conteneur à joindre (défaut : le premier publié)")],
             required: ["id", "service", "method", "path"]),
        Tool(name: "sandbox_secret", description: "Valeur d'un secret généré pour un bac à sable isolé créé par cet agent (devSecrets: true), par exemple le mot de passe d'un compte à saisir dans un navigateur. Seulement les valeurs propres au bac à sable (jamais celles du trousseau), détruites avec lui. Renvoie {name, value}.",
             properties: ["id": string("Identifiant du bac à sable"), "name": string("Nom du secret dans la configuration (ex. kc-db-password)")],
             required: ["id", "name"]),
        Tool(name: "sandbox_list", description: "Lister les bacs à sable en marche et leurs URL.", properties: [:], required: []),
        Tool(name: "sandbox_destroy", description: "Supprimer un bac à sable (conteneurs, réseau, volumes).",
             properties: ["id": string("Identifiant du bac à sable")], required: ["id"]),
        Tool(name: "containers", description: "Lister les conteneurs du moteur (état, ports, URL).", properties: [:], required: []),
        Tool(name: "logs", description: "Dernières lignes du journal d'un conteneur.",
             properties: ["container": string("Nom ou identifiant du conteneur"), "tail": integer("Nombre de lignes (défaut 100)")], required: ["container"]),
        Tool(name: "request_open", description: "Ouvrir une demande de fusion.",
             properties: ["project": project, "source": string("Branche source"), "target": string("Branche cible"),
                          "title": string("Titre"), "body": string("Description")],
             required: ["project", "source", "target"]),
        Tool(name: "request_list", description: "Lister les demandes de fusion d'un projet.",
             properties: ["project": project, "all": .object(["type": "boolean", "description": "Inclure fusionnées et fermées"])], required: ["project"]),
        Tool(name: "request_show", description: "Détail d'une demande : changements, conflits, vérifications, discussion.",
             properties: ["project": project, "number": integer("Numéro")], required: ["project", "number"]),
        Tool(name: "request_schema", description: "Diff de schéma des bases Postgres d'une demande (lecture seule) : pg_dump --schema-only normalisé dans les deux branches en marche ; « compared: false » si une branche n'est pas en marche. Les données ne sont jamais lues.",
             properties: ["project": project, "number": integer("Numéro")], required: ["project", "number"]),
        Tool(name: "request_test", description: "Essai d'exécution d'une demande : démarre l'environnement fusionné à part et vérifie sa stabilité.",
             properties: ["project": project, "number": integer("Numéro")], required: ["project", "number"]),
        Tool(name: "request_comment", description: "Commenter une demande.",
             properties: ["project": project, "number": integer("Numéro"), "body": string("Message")], required: ["project", "number", "body"]),
        Tool(name: "request_merge", description: "Fusionner une demande (refusé si la cible est protégée ou si des changements ont été demandés).",
             properties: ["project": project, "number": integer("Numéro"),
                          "resolutions": .object(["type": "object", "description": "Résolution des conflits : id → \"source\", \"target\", \"delete\" ou valeur JSON"])],
             required: ["project", "number"]),
    ]

    // MARK: Exécution

    struct Arguments {
        let values: [String: JSONValue]
        init(_ values: [String: JSONValue]) { self.values = values }

        func string(_ key: String) throws -> String {
            guard let value = values[key]?.stringValue, !value.isEmpty else { throw ToolError("paramètre « \(key) » manquant") }
            return value
        }
        func optionalString(_ key: String) -> String? { values[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        func integer(_ key: String) throws -> Int {
            guard case .number(let value)? = values[key] else { throw ToolError("paramètre « \(key) » manquant") }
            return Int(value)
        }
        func strings(_ key: String) -> [String] { (values[key]?.arrayValue ?? []).compactMap(\.stringValue) }
        func object(_ key: String) -> [String: JSONValue] { values[key]?.objectValue ?? [:] }
        func bool(_ key: String) -> Bool { values[key] == .bool(true) }
        /// Objet {clé: texte} ; une liste devient une valeur séparée par des virgules (`roles`).
        func texts(_ key: String) -> [String: String] {
            (values[key]?.objectValue ?? [:]).compactMapValues { value in
                switch value {
                case .string(let text): text
                case .array(let items): items.compactMap(\.stringValue).joined(separator: ",")
                case .number(let number): number == number.rounded() ? String(Int(number)) : String(number)
                case .bool(let flag): String(flag)
                default: nil
                }
            }
        }
    }

    private func sheet(_ arguments: Arguments) throws -> Sheet {
        try origamist.sheet(named: arguments.string("project"))
    }

    private func engine() throws -> DockerEngine {
        guard FileManager.default.fileExists(atPath: EngineLocator.socketPath) else {
            throw ToolError("Le moteur Origami n'est pas démarré : lancez l'application Origami ou origami-engine run.")
        }
        return DockerEngine(socketPath: EngineLocator.socketPath)
    }

    /// La presse d'un projet, comme pour la CLI, mais muette : ses messages sont recueillis
    /// (stdout est ici le canal JSON-RPC).
    private func pressroom(_ sheet: Sheet) throws -> Pressroom {
        try Pressroom(origamist: origamist, sheet: sheet, engine: engine(), log: PressLog(echo: false))
    }

    /// Instantané désigné pour une restauration, toujours pris dans le projet demandé : un instantané
    /// d'un autre projet est refusé, même désigné par un préfixe de son identifiant.
    func ownImprint(_ reference: String, in sheet: Sheet) throws -> Imprint {
        let imprint: Imprint
        do {
            imprint = try origamist.imprint(reference, in: sheet)
        } catch {
            let prefix = reference.lowercased()
            for other in try origamist.portfolio.sheets() where other.id != sheet.id {
                if prefix.count >= 4, try origamist.imprints(in: other).contains(where: { $0.id.uuidString.lowercased().hasPrefix(prefix) }) {
                    throw ToolError("Refusé : l'instantané \(reference) appartient au projet \(other.name), pas à \(sheet.name).")
                }
            }
            throw error
        }
        guard imprint.sheetID == sheet.id else {
            throw ToolError("Refusé : l'instantané \(imprint.shortID) n'appartient pas au projet \(sheet.name).")
        }
        return imprint
    }

    private func json<T: Encodable>(_ value: T) throws -> JSONValue {
        try CanonicalJSON.decode(JSONValue.self, from: CanonicalJSON.encode(value))
    }

    private func diagram(_ diagram: FoldDiagram) -> JSONValue {
        .array(diagram.steps.map { step in
            .object([
                "resource": .string("\(step.kind.rawValue)/\(step.name)"),
                "change": .string(step.action.rawValue),
                "fields": .array(step.fields.filter { $0.path != .name }.map {
                    .object(["path": .string($0.path.description), "before": $0.before ?? .null, "after": $0.after ?? .null])
                }),
            ])
        })
    }

    /// Un agent ne peut pas introduire de montage du Mac ni de référence de secret : seul un humain
    /// le peut. Sans cette règle, un agent (ou une injection de prompt) pourrait commiter un montage de
    /// `/Users` ou une variable `secret:…`, démarrer un bac à sable et lire le résultat dans les journaux.
    private func admit(_ pattern: CreasePattern, baselines: [CreasePattern]) throws {
        let (binds, secrets) = Trial.novelties(pattern, baselines: baselines)
        if !binds.isEmpty {
            throw ToolError("Refusé : un agent ne peut pas ajouter de montage du Mac (\(binds.sorted().joined(separator: ", "))). Demandez à l'utilisateur de l'ajouter lui-même.")
        }
        if !secrets.isEmpty {
            throw ToolError("Refusé : un agent ne peut pas ajouter de référence de secret (\(secrets.sorted().joined(separator: ", "))). Demandez à l'utilisateur de l'ajouter lui-même.")
        }
        let altered = Trial.alteredSensitiveFacets(pattern, baselines: baselines)
        if !altered.isEmpty {
            throw ToolError("Refusé : un agent ne peut pas créer ni modifier un service qui reçoit un secret ou monte un dossier du Mac (\(altered.joined(separator: ", "))). Demandez à l'utilisateur de faire ce changement.")
        }
    }

    /// Valeurs de tous les secrets référencés par n'importe quel commit (un conteneur, un bac à sable
    /// ou un essai peut tourner sur une version ancienne), à retirer des journaux. Échoue plutôt que
    /// de renvoyer un journal qu'on n'aurait pas pu expurger.
    private func knownSecretValues() throws -> Set<String> {
        var values = Set<String>()
        for sheet in try origamist.portfolio.sheets() {
            let patterns = try origamist.portfolio.creases(sheetID: sheet.id, idPrefix: "").map { try origamist.pattern(at: $0.id.uuidString, in: sheet) }
            do {
                values.formUnion(try Trial.secretValues(project: sheet.name, patterns: patterns, secrets: KeychainSecretStore()))
            } catch {
                throw ToolError("Journaux non affichés : impossible de lire les secrets de \(sheet.name) pour les masquer (\(error.localizedDescription)).")
            }
        }
        return values
    }

    func call(_ name: String, _ arguments: Arguments) async throws -> JSONValue {
        switch name {
        case "engine_status":
            let info = try await engine().info()
            return .object(["product": .string(info.product), "version": .string(info.version), "cpus": .number(Double(info.cpus)),
                            "memoryBytes": .number(Double(info.memory)), "socket": .string(info.socketPath)])

        case "list_projects":
            return .array(try origamist.portfolio.sheets().map {
                .object(["name": .string($0.name), "kind": .string($0.kind.rawValue), "origin": $0.origin.map { .string($0.name) } ?? .null])
            })

        case "list_tags":
            let sheet = try sheet(arguments)
            return .array(try origamist.portfolio.tags(sheetID: sheet.id).map {
                .object(["name": .string($0.name), "commit": .string(JSONView.short($0.creaseID)), "date": JSONView.date($0.createdAt)])
            })

        case "audit_log":
            let sheet = try sheet(arguments)
            let limit = min(max((try? arguments.integer("limit")) ?? 50, 1), Self.auditLimit)
            return .array(try origamist.portfolio.auditEvents(sheetID: sheet.id).suffix(limit).map { event in
                .object(["sequence": .number(Double(event.sequence)), "action": .string(event.action), "actor": .string(event.actor),
                         "date": JSONView.date(event.createdAt),
                         // Le chemin d'un dépôt lié est un chemin du Mac : il n'a rien à faire chez l'agent.
                         "details": .object(event.details.filter { $0.key != "repository" }.mapValues(JSONValue.string))])
            })

        case "create_project":
            let kind = EnvironmentKind(rawValue: arguments.optionalString("kind") ?? "full") ?? .full
            let sheet = try origamist.createSheet(named: try arguments.string("name"), kind: kind)
            return .object(["name": .string(sheet.name), "activeBranch": "main"])

        case "list_branches":
            let sheet = try sheet(arguments)
            let running = (try? await Press(engine: engine()).runningFlaps(sheetID: sheet.id)) ?? []
            return .array(try origamist.portfolio.flaps(sheetID: sheet.id).map { flap in
                .object(["name": .string(flap.name), "active": .bool(flap.id == sheet.activeFlapID),
                         "protected": .bool(flap.protected), "running": .bool(running.contains(flap.id)),
                         "head": .string(String(flap.headCreaseID.uuidString.prefix(8)).lowercased())])
            })

        case "create_branch":
            let sheet = try sheet(arguments)
            let flap = try origamist.createFlap(named: try arguments.string("name"), in: sheet, from: arguments.optionalString("from"))
            return .object(["name": .string(flap.name), "from": .string(String(flap.forkCreaseID.uuidString.prefix(8)).lowercased())])

        case "show_config":
            let sheet = try sheet(arguments)
            return try json(try origamist.pattern(at: try arguments.string("ref"), in: sheet).sketch())

        case "commit_config":
            let sheet = try sheet(arguments)
            guard let config = arguments.values["config"] else { throw ToolError("paramètre « config » manquant") }
            let sketch = try CanonicalJSON.decode(Sketch.self, from: CanonicalJSON.encode(config))
            let branch = try arguments.string("branch")
            let before = try origamist.pattern(at: branch, in: sheet)
            try admit(try sketch.crease(kind: sheet.kind, previous: before), baselines: [before])
            let crease = try origamist.crease(sketch, on: branch, in: sheet, message: try arguments.string("message"))
            let after = try origamist.pattern(at: crease.id.uuidString, in: sheet)
            return .object(["commit": .string(crease.shortID), "changes": diagram(Diagrammer.diagram(from: before, to: after))])

        case "diff":
            let sheet = try sheet(arguments)
            return diagram(try origamist.diagram(from: try arguments.string("from"), to: try arguments.string("to"), in: sheet))

        case "project_graph":
            let sheet = try sheet(arguments)
            let ref = try arguments.optionalString("ref") ?? origamist.activeFlap(of: sheet).name
            let pattern = try origamist.pattern(at: ref, in: sheet)
            return try json(FoldMap.make(pattern, revisions: await GraphCommand.revisions(sheet, pattern)))

        case "history":
            let sheet = try sheet(arguments)
            let ref = try arguments.optionalString("ref") ?? origamist.activeFlap(of: sheet).name
            let limit = (try? arguments.integer("limit")) ?? 20
            return .array(try origamist.history(of: ref, in: sheet).prefix(limit).map { crease in
                .object(["commit": .string(crease.shortID), "message": .string(crease.message), "author": .string(crease.author),
                         "kind": .string(crease.kind.rawValue), "date": .string(ISO8601DateFormatter().string(from: crease.createdAt))])
            })

        case "start_branches", "stop_branches":
            let sheet = try sheet(arguments)
            let press = Press(engine: try engine(), desk: SocketWorkshopDesk.standard())
            let named = Set(try arguments.strings("branches").map { try origamist.flap($0, in: sheet).id })
            let current = try await press.runningFlaps(sheetID: sheet.id)
            let running = name == "start_branches" ? current.union(named) : (named.isEmpty ? [] : current.subtracting(named))
            if running.isEmpty {
                try await press.stopAll(sheetID: sheet.id)
                return .object(["running": .array([])])
            }
            let flaps = try origamist.portfolio.flaps(sheetID: sheet.id).filter { running.contains($0.id) }
            var patterns: [UUID: CreasePattern] = [:]
            for flap in flaps { patterns[flap.id] = try origamist.pattern(at: flap.name, in: sheet) }
            let plan = try PressPlan.make(project: sheet.name, sheetID: sheet.id,
                                          flaps: Dictionary(uniqueKeysWithValues: flaps.map { ($0.id, $0.name) }),
                                          active: sheet.activeFlapID, patterns: patterns, secrets: KeychainSecretStore(),
                                          sources: try ReamDesk.forProject(origamist, sheet),
                                          pinned: try await press.pinned(sheetID: sheet.id),
                                          sharedFolders: EngineLocator.sharedFolders())
            let report = try await press.apply(plan)
            let containers = plan.plies.plies.filter { $0.kind == .container }
            return .object([
                "running": .array(flaps.map { .string($0.name) }),
                "created": .array(report.created.map(JSONValue.string)),
                "removed": .array(report.removed.map(JSONValue.string)),
                "containers": .number(Double(containers.count)),
                "sharedServices": .number(Double(containers.reduce(0) { $0 + $1.flaps.count } - containers.count)),
            ])

        case "branch_sleep":
            let sheet = try sheet(arguments)
            let branches = arguments.strings("branches")
            guard !branches.isEmpty else { throw ToolError("paramètre « branches » manquant") }
            let room = try pressroom(sheet)
            let frozen = try await room.press.sleep(flaps: try room.ids(branches), sheetID: sheet.id)
            return .object(["branches": .array(branches.map(JSONValue.string)), "frozen": .array(frozen.map(JSONValue.string))])

        case "branch_wake":
            let sheet = try sheet(arguments)
            let requested = arguments.strings("branches")
            let branches = requested.isEmpty ? [try origamist.activeFlap(of: sheet).name] : requested
            let room = try pressroom(sheet)
            let thawed = try await room.press.wake(flaps: try room.ids(branches), sheetID: sheet.id)
            return .object(["branches": .array(branches.map(JSONValue.string)), "thawed": .array(thawed.map(JSONValue.string))])

        case "snapshot_create":
            let sheet = try sheet(arguments)
            let flap = try origamist.flap(try arguments.string("branch"), in: sheet)
            let (taken, outcome) = try await pressroom(sheet).imprint(flap, message: arguments.optionalString("message") ?? "")
            guard let imprint = taken else {
                throw ToolError(([Pressroom.nothingToImprint(flap)] + outcome.skipped).joined(separator: "\n"))
            }
            return SnapshotCommand.view(imprint, branch: flap.name, exclusive: nil, notes: outcome.notes + outcome.skipped)

        case "snapshot_list":
            let sheet = try sheet(arguments)
            return .array(try await SnapshotCommand.inventory(origamist, sheet).map {
                SnapshotCommand.view($0.imprint, branch: $0.branch, exclusive: $0.exclusive, notes: [])
            })

        case "snapshot_restore":
            let sheet = try sheet(arguments)
            let flap = try origamist.flap(try arguments.string("branch"), in: sheet)
            // Jamais sur une branche protégée, quel que soit `confirmed` : écraser les données d'une
            // branche protégée reste une décision humaine (origami restore <réf> --with-data).
            guard !flap.protected else {
                throw ToolError("Refusé : la branche « \(flap.name) » est protégée ; un agent ne peut pas y restaurer de données. Restaurez sur une autre branche, ou demandez à l'utilisateur.")
            }
            let imprint = try ownImprint(try arguments.string("snapshot"), in: sheet)
            // Seulement un instantané pris sur cette même branche : sinon un agent pourrait faire passer
            // les données d'une autre branche (protégée, par exemple) dans une branche qu'il configure.
            guard imprint.flapID == flap.id else {
                throw ToolError("Refusé : l'instantané \(imprint.shortID) n'a pas été pris sur « \(flap.name) » ; un agent ne restaure que les instantanés de la branche elle-même. Demandez à l'utilisateur (origami restore <réf> --with-data).")
            }
            let room = try pressroom(sheet)
            let outcome = try await room.restoreData(imprint, on: flap)
            return .object([
                "snapshot": .string(imprint.shortID), "branch": .string(flap.name),
                "restored": .array(outcome.restored.map(JSONValue.string)),
                "skipped": .array(outcome.skipped.map(JSONValue.string)),
                "notes": .array(room.log.lines.map(JSONValue.string)),
            ])

        case "branch_cost":
            let sheet = try sheet(arguments)
            let names = Dictionary(uniqueKeysWithValues: try origamist.portfolio.flaps(sheetID: sheet.id).map { ($0.id, $0.name) })
            return JSONView.costs(FlapLedger.current(), sheet: sheet.id, names: names)

        case "sandbox_create", "sandbox_check":
            let sheet = try sheet(arguments)
            let ref = try arguments.optionalString("ref") ?? origamist.activeFlap(of: sheet).name
            let request = SandboxSupport.Request(services: arguments.texts("services"), only: arguments.strings("only"),
                                                 devSecrets: arguments.bool("devSecrets"), secretsFrom: arguments.optionalString("secretsFrom"), agent: true,
                                                 extraServices: arguments.object("extraServices"), secretValues: arguments.texts("secretValues"))
            do {
                let prepared = try SandboxSupport.prepare(origamist, sheet, ref: ref, request)
                if name == "sandbox_check" {
                    let engine = FileManager.default.fileExists(atPath: EngineLocator.socketPath) ? DockerEngine(socketPath: EngineLocator.socketPath) : nil
                    return try json(await Sandboxes.check(project: sheet.name, ref: ref, pattern: prepared.pattern, secrets: KeychainSecretStore(),
                                                          sources: prepared.sources, options: prepared.options, engine: engine))
                }
                let info = try await Sandboxes(engine: try engine(), desk: SocketWorkshopDesk.standard())
                    .create(project: sheet.name, ref: ref, pattern: prepared.pattern, secrets: KeychainSecretStore(),
                            sources: prepared.sources, agent: origamist.actor, options: prepared.options)
                var details = ["id": info.id, "ref": ref]
                if !request.services.isEmpty { details["services"] = request.services.keys.sorted().joined(separator: ",") }
                if !request.extraServices.isEmpty { details["extraServices"] = request.extraServices.keys.sorted().joined(separator: ",") }
                if !request.only.isEmpty { details["only"] = request.only.joined(separator: ",") }
                if request.devSecrets { details["devSecrets"] = "oui" }
                if request.secretsFrom != nil { details["secretsFrom"] = "oui" }
                try? origamist.recordSandbox("create", in: sheet, details)
                return try json(info)
            } catch let error as ToolError {
                throw error
            } catch {
                // Erreur structurée, lisible par l'agent : catégorie, message et commandes à proposer.
                throw ToolError(SandboxSupport.failure(SandboxProblem.classify(error, project: sheet.name, ref: ref)).description)
            }

        case "sandbox_update":
            let sandboxes = Sandboxes(engine: try engine(), desk: SocketWorkshopDesk.standard())
            let id = try arguments.string("id")
            // Seulement le bac à sable de cet agent, et seulement s'il est isolé.
            _ = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: true)
            let located = try await SandboxSupport.locate(origamist, sandboxes, id)
            guard let state = sandboxes.vault.state(located.info.id) else {
                throw ToolError("Bac à sable créé avant les mises à jour : sandbox_destroy puis sandbox_create.")
            }
            let request = SandboxSupport.Request(services: arguments.texts("services"), agent: true, extraServices: arguments.object("extraServices"),
                                                 secretValues: arguments.texts("secretValues"))
            do {
                let prepared = try SandboxSupport.prepare(origamist, located.sheet, ref: located.info.ref, base: state.pattern, request)
                let info = try await sandboxes.update(located.info.id, pattern: prepared.pattern, also: Array(request.extraServices.keys),
                                                      secrets: KeychainSecretStore(), values: request.secretValues, sources: prepared.sources)
                var details = ["id": info.id]
                if !request.extraServices.isEmpty { details["extraServices"] = request.extraServices.keys.sorted().joined(separator: ",") }
                if !request.services.isEmpty { details["services"] = request.services.keys.sorted().joined(separator: ",") }
                try? origamist.recordSandbox("update", in: located.sheet, details)
                return try json(info)
            } catch let error as ToolError {
                throw error
            } catch {
                throw ToolError(SandboxSupport.failure(SandboxProblem.classify(error, project: located.sheet.name, ref: located.info.ref)).description)
            }

        case "sandbox_restart":
            let sandboxes = Sandboxes(engine: try engine(), desk: SocketWorkshopDesk.standard())
            let id = try arguments.string("id")
            _ = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: true)
            let located = try await SandboxSupport.locate(origamist, sandboxes, id)
            try await sandboxes.restart(located.info.id, service: try arguments.string("service"))
            return .object(["ok": .bool(true)])

        case "sandbox_list":
            return try json(try await Sandboxes(engine: try engine(), desk: SocketWorkshopDesk.standard()).list())

        case "sandbox_destroy":
            let sandboxes = Sandboxes(engine: try engine(), desk: SocketWorkshopDesk.standard())
            let id = try arguments.string("id")
            // Seulement un bac à sable de cet agent ; sinon « introuvable », sans en révéler l'existence.
            let info: SandboxInfo
            do {
                info = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: false)
            } catch let problem as SandboxProblem {
                throw ToolError(SandboxSupport.failure(problem).description)
            }
            await sandboxes.destroy(info.id)
            if let sheet = try? origamist.sheet(named: info.project) {
                try? origamist.recordSandbox("destroy", in: sheet, ["id": info.id])
            }
            return .object(["destroyed": .string(id)])

        case "sandbox_exec":
            let engine = try engine()
            let sandboxes = Sandboxes(engine: engine, desk: SocketWorkshopDesk.standard())
            let service = try arguments.string("service")
            let command = arguments.strings("command")
            do {
                let id = try arguments.string("id")
                // Seulement le bac à sable de cet agent, et seulement s'il est isolé (aucune valeur du trousseau).
                _ = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: true)
                let located = try await SandboxSupport.locate(origamist, sandboxes, id)
                let result = try await sandboxes.exec(located.info.id, service: service, command: command,
                                                      timeout: TimeInterval((try? arguments.integer("timeout")) ?? 120),
                                                      redact: try await SandboxSupport.secretValues(engine, located))
                try? origamist.recordSandbox("exec", in: located.sheet, ["id": located.info.id, "service": service,
                                                                        "command": command.first ?? "", "exitCode": String(result.exitCode)])
                return try json(result)
            } catch let problem as SandboxProblem {
                throw ToolError(SandboxSupport.failure(problem).description)
            }

        case "sandbox_secret":
            let engine = try engine()
            let sandboxes = Sandboxes(engine: engine, desk: SocketWorkshopDesk.standard())
            let name = try arguments.string("name")
            do {
                let id = try arguments.string("id")
                // Seulement le bac à sable de cet agent, et seulement s'il est isolé : toutes ses valeurs ont été générées pour lui.
                _ = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: true)
                let located = try await SandboxSupport.locate(origamist, sandboxes, id)
                let value = try SandboxSupport.headerSecret(name, located, sandboxes)
                // Le nom seulement, jamais la valeur.
                try? origamist.recordSandbox("secret", in: located.sheet, ["id": located.info.id, "name": name])
                return .object(["name": .string(name), "value": .string(value)])
            } catch let problem as SandboxProblem {
                throw ToolError(SandboxSupport.failure(problem).description)
            }

        case "sandbox_http":
            let engine = try engine()
            let sandboxes = Sandboxes(engine: engine, desk: SocketWorkshopDesk.standard())
            let service = try arguments.string("service")
            let method = try arguments.string("method")
            let path = try arguments.string("path")
            do {
                let id = try arguments.string("id")
                // Seulement le bac à sable de cet agent, et seulement s'il est isolé (aucune valeur du trousseau).
                _ = try Sandboxes.admitAgent(try await sandboxes.info(id), id: id, actor: origamist.actor, needsIsolation: true)
                let located = try await SandboxSupport.locate(origamist, sandboxes, id)
                let designated = try arguments.optionalString("secretHeader").map { try SandboxSupport.assignments([$0], option: "secretHeader").first! }
                var value: String?
                if let designated { value = try SandboxSupport.headerSecret(designated.value, located, sandboxes) }
                let headerValue = value
                let request = SandboxHTTPRequest(method: method, path: path, headers: arguments.texts("headers"),
                                                 body: arguments.optionalString("body"), internalCall: arguments.bool("internal"),
                                                 secretHeader: designated.map { (header: $0.key, secret: $0.value) },
                                                 user: arguments.texts("user"), port: try? arguments.integer("port"))
                let response = try await sandboxes.http(located.info.id, service: service, request: request,
                                                        redact: try await SandboxSupport.secretValues(engine, located),
                                                        secret: { _ in headerValue })
                try? origamist.recordSandbox("http", in: located.sheet, ["id": located.info.id, "service": service, "method": method.uppercased(),
                                                                        "path": String(path.prefix(200)), "status": String(response.status)])
                return try json(response)
            } catch let problem as SandboxProblem {
                throw ToolError(SandboxSupport.failure(problem).description)
            }

        case "containers":
            return .array(try await engine().containers().map { container in
                .object(["name": .string(container.name), "image": .string(container.image), "state": .string(container.state.rawValue),
                         "status": .string(container.status),
                         "urls": .array(container.ports.compactMap(\.localURL).map { .string($0.absoluteString) })])
            })

        case "logs":
            let engine = try engine()
            let wanted = try arguments.string("container")
            guard let container = try await engine.containers().first(where: { $0.name == wanted || $0.id.hasPrefix(wanted) }) else {
                throw ToolError("conteneur introuvable : \(wanted)")
            }
            let lines = try await engine.logs(container: container.id, tail: (try? arguments.integer("tail")) ?? 100)
            // Valeurs masquées avec leurs formes base64 et hexadécimale. Bac à sable isolé : aucune valeur du
            // trousseau n'y est entrée, on masque ses secrets sans lire le trousseau. Autre bac à sable : aussi
            // les valeurs de son coffre (`--secrets-from`, `--dev-secrets`), absentes du trousseau.
            let secrets: Set<String>
            let sandboxes = Sandboxes(engine: engine, desk: SocketWorkshopDesk.standard())
            if container.labels["dev.origami.sandbox"] == "1", let id = container.labels["dev.origami.sheet"] {
                let carried: Set<String>
                if container.labels["dev.origami.sandbox.isolated"] == "1" {
                    do {
                        carried = try await SandboxSupport.secretValues(engine, try await SandboxSupport.locate(origamist, sandboxes, id))
                    } catch let problem as SandboxProblem {
                        throw ToolError(SandboxSupport.failure(problem).description)
                    }
                } else {
                    carried = try knownSecretValues()
                }
                secrets = sandboxes.redactionValues(id, extra: carried)
            } else {
                secrets = Sandboxes.redactionForms(try knownSecretValues())
            }
            return .array(lines.map {
                .object(["stream": .string($0.stream == .stderr ? "stderr" : "stdout"), "text": .string(Trial.scrub($0.text, values: secrets))])
            })

        case "request_open":
            let sheet = try sheet(arguments)
            let request = try origamist.openRequest(try arguments.string("source"), into: try arguments.string("target"), in: sheet,
                                                    title: arguments.optionalString("title") ?? "", body: arguments.optionalString("body") ?? "")
            return .object(["number": .number(Double(request.number)), "title": .string(request.title)])

        case "request_list":
            let sheet = try sheet(arguments)
            let all = arguments.values["all"] == .bool(true)
            return .array(try origamist.requests(in: sheet, status: all ? nil : .open).map { request in
                let (source, target) = (try? origamist.flaps(of: request)) ?? (nil, nil)
                return .object(["number": .number(Double(request.number)), "title": .string(request.title), "status": .string(request.status.rawValue),
                                "source": .string(source?.name ?? ""), "target": .string(target?.name ?? "")])
            })

        case "request_show":
            let sheet = try sheet(arguments)
            let request = try origamist.request(try arguments.integer("number"), in: sheet)
            // Vérification informative du schéma des bases (voir request_schema pour le détail).
            let schema = await SchemaCheck.diagram(origamist, sheet, request).map { [SchemaCheck.check($0)] } ?? []
            var result: [String: JSONValue] = [
                "number": .number(Double(request.number)), "title": .string(request.title), "body": .string(request.body),
                "status": .string(request.status.rawValue),
                "checks": .array((origamist.checks(for: request, in: sheet) + schema).map {
                    .object(["check": .string($0.title), "status": .string($0.status.rawValue), "detail": .string($0.detail)])
                }),
                "notes": .array(try origamist.portfolio.notes(requestID: request.id).map { .object(["author": .string($0.author), "body": .string($0.body)]) }),
                "reviews": .array(try origamist.portfolio.reviews(requestID: request.id).map {
                    .object(["author": .string($0.author), "verdict": .string($0.verdict.rawValue), "body": .string($0.body)])
                }),
            ]
            if request.status == .open, let plan = try? origamist.plan(of: request, in: sheet), let target = try origamist.flaps(of: request).target {
                result["changes"] = diagram(Diagrammer.diagram(from: try origamist.pattern(at: target.name, in: sheet), to: plan.result.pattern))
                result["conflicts"] = .array(plan.result.tears.map {
                    .object(["id": .string($0.id), "kind": .string($0.kind.rawValue), "base": $0.base ?? .null,
                             "source": $0.source ?? .null, "target": $0.target ?? .null])
                })
            }
            return .object(result)

        case "request_schema":
            let sheet = try sheet(arguments)
            let request = try origamist.request(try arguments.integer("number"), in: sheet)
            guard let diagram = await SchemaCheck.diagram(origamist, sheet, request) else {
                return .object(["services": .array([]), "detail": .string("Aucune base Postgres, ou demande fermée.")])
            }
            return .object(["services": SchemaCheck.json(diagram), "check": .string(SchemaCheck.check(diagram).status.rawValue),
                            "detail": .string(diagram.summary)])

        case "request_test":
            let sheet = try sheet(arguments)
            let number = try arguments.integer("number")
            let request = try origamist.request(number, in: sheet)
            let (source, target) = try origamist.flaps(of: request)
            guard let source, let target else { throw ToolError("une branche de la demande a été supprimée") }
            let plan = try origamist.plan(of: request, in: sheet)
            guard plan.result.isClean else { throw ToolError("la demande a des conflits : résolvez-les avant l'essai") }
            let outcome = await Trial(engine: try engine(), desk: SocketWorkshopDesk.standard()).run(project: sheet.name, id: UUID(), pattern: plan.result.pattern,
                                                               baseline: try origamist.pattern(at: target.name, in: sheet), secrets: KeychainSecretStore(),
                                                               sources: try ReamDesk.forProject(origamist, sheet))
            try origamist.recordInspection(number, in: sheet, passed: outcome.passed, detail: outcome.detail,
                                           source: source.headCreaseID, target: target.headCreaseID)
            return .object(["passed": .bool(outcome.passed), "detail": .string(outcome.detail)])

        case "request_comment":
            let sheet = try sheet(arguments)
            try origamist.comment(on: try arguments.integer("number"), in: sheet, try arguments.string("body"))
            return .object(["commented": .bool(true)])

        case "request_merge":
            let sheet = try sheet(arguments)
            var mends: [String: Mend] = [:]
            for (id, value) in arguments.values["resolutions"]?.objectValue ?? [:] {
                switch value.stringValue {
                case "source": mends[id] = .keepSource
                case "target": mends[id] = .keepTarget
                case "delete": mends[id] = .manual(nil)
                default: mends[id] = .manual(value)
                }
            }
            let number = try arguments.integer("number")
            let request = try origamist.request(number, in: sheet)
            // Seule la cible fait foi : la source peut venir de l'agent lui-même.
            guard let target = try origamist.flaps(of: request).target else { throw ToolError("la branche cible de la demande a été supprimée") }
            try admit(try origamist.plan(of: request, in: sheet, mends: mends).result.pattern,
                      baselines: [try origamist.pattern(at: target.name, in: sheet)])
            do {
                // confirmed: false — jamais de confirmation automatique sur une branche protégée.
                let crease = try origamist.merge(request: number, in: sheet, mends: mends, confirmed: false)
                return .object(["merged": .bool(true), "commit": .string(crease.shortID)])
            } catch let tears as UnmendedTears {
                throw ToolError("conflits à résoudre : " + tears.tears.map(\.id).joined(separator: ", "))
            }

        default:
            throw ToolError("outil inconnu : \(name)")
        }
    }
}

// Littéraux pour écrire les réponses JSON-RPC de façon lisible.
extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}
