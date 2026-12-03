import ArgumentParser
import Foundation
import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// `origami kube` : les branches d'un projet sur le cluster Kubernetes de la VM (Réglages ›
/// Kubernetes), chacune dans son namespace. Même configuration, mêmes secrets et mêmes images que
/// `origami up` ; les ports publiés deviennent des services LoadBalancer sur localhost.
struct KubeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kube",
        abstract: "Déployer des branches sur le cluster Kubernetes de la VM (un namespace par branche).",
        subcommands: [Up.self, Down.self, Status.self, Sandbox.self]
    )

    /// Pupitre du cluster du moteur en marche, ou une erreur qui dit quoi faire.
    static func cluster() async throws -> ClusterDesk {
        guard let desk = SocketWorkshopDesk.standard() else {
            throw ValidationError("Le moteur Origami n'est pas démarré.")
        }
        let state = try await desk.kubeState()
        guard state.enabled else {
            throw ValidationError("Kubernetes est désactivé : Réglages › Kubernetes (ou \"kubernetes\": true dans ~/.origami/engine.json), puis redémarrer le moteur.")
        }
        guard state.ready else { throw ValidationError("Le cluster Kubernetes démarre encore : réessayez dans quelques secondes.") }
        return try await ClusterDesk.standard(desk: desk)
    }

    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Déployer des branches (par défaut : la branche active).")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branches à déployer.") var branches: [String] = []
        @Option(help: "Attendre que les services soient prêts, au plus ce nombre de secondes (0 : ne pas attendre).") var wait = 180

        func run() async throws {
            // Ligne par ligne, même redirigée : un déploiement peut durer.
            setvbuf(stdout, nil, _IOLBF, 0)
            let room = try Pressroom(workspace)
            let cluster = try await KubeCommand.cluster()
            let active = try room.origamist.activeFlap(of: room.sheet).id
            let tessellator = Tessellator(cluster: cluster, engine: DockerEngine(socketPath: EngineLocator.socketPath))
            let wanted = branches.isEmpty ? [try room.origamist.activeFlap(of: room.sheet).name] : branches
            for branch in wanted {
                let flap = try room.origamist.flap(branch, in: room.sheet)
                let tessellation = try Tessellator.render(
                    project: room.sheet.name, sheetID: room.sheet.id, flap: flap.id, branch: flap.name,
                    pattern: try room.origamist.pattern(at: flap.name, in: room.sheet),
                    secrets: room.secrets, sources: room.sources, sharedFolders: EngineLocator.sharedFolders(),
                    active: flap.id == active)
                print("\(flap.name) → namespace \(tessellation.namespace)")
                let applied = try await tessellator.up(tessellation, sheetID: room.sheet.id) { print(Style.dim("  \($0)")) }
                print(Style.dim("  \(applied.count) objet(s) appliqué(s)"))
                for published in tessellation.published {
                    for port in published.ports { print("  \(published.service) : http://localhost:\(port)") }
                }
                if wait > 0 { try await KubeCommand.waitReady(tessellator, namespace: tessellation.namespace, seconds: wait) }
            }
        }
    }

    struct Down: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Retirer des branches du cluster (namespace et données de ses volumes).")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branches à retirer (par défaut : la branche active).") var branches: [String] = []

        func run() async throws {
            let room = try Pressroom(workspace)
            let tessellator = Tessellator(cluster: try await KubeCommand.cluster(), engine: DockerEngine(socketPath: EngineLocator.socketPath))
            let wanted = branches.isEmpty ? [try room.origamist.activeFlap(of: room.sheet).name] : branches
            for branch in wanted {
                let namespace = Tessellator.namespace(project: room.sheet.name, branch: try room.origamist.flap(branch, in: room.sheet).name)
                try await tessellator.down(namespace: namespace)
                print("namespace \(namespace) supprimé")
            }
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "État des services d'une branche sur le cluster.")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branche (par défaut : la branche active).") var branch: String?

        func run() async throws {
            let room = try Pressroom(workspace)
            let tessellator = Tessellator(cluster: try await KubeCommand.cluster(), engine: DockerEngine(socketPath: EngineLocator.socketPath))
            let name = try branch.map { try room.origamist.flap($0, in: room.sheet).name } ?? room.origamist.activeFlap(of: room.sheet).name
            let namespace = Tessellator.namespace(project: room.sheet.name, branch: name)
            let services = try await tessellator.status(namespace: namespace)
            guard !services.isEmpty else { return print("\(name) n'est pas déployée sur le cluster (origami kube up \(name)).") }
            print("namespace \(namespace)")
            for service in services {
                print((service.ready ? Style.green("  ✓ ") : Style.dim("  · ")) + "\(service.service)  " + Style.dim(service.detail))
            }
        }
    }

    /// Bacs à sable sur Kubernetes : une branche dans un namespace jetable, avec des secrets générés
    /// pour lui (le trousseau n'est jamais lu) et ses propres ports sur localhost.
    struct Sandbox: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Bacs à sable sur Kubernetes : namespace jetable, secrets générés.",
            subcommands: [SandboxUp.self, SandboxDown.self, SandboxList.self]
        )
    }

    struct SandboxUp: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "up", abstract: "Créer un bac à sable d'une branche (par défaut : la branche active).")
        @OptionGroup var workspace: Workspace
        @Argument(help: "Branche, tag ou commit.") var ref: String?
        @Option(help: "Attendre que les services soient prêts, au plus ce nombre de secondes.") var wait = 180

        func run() async throws {
            setvbuf(stdout, nil, _IOLBF, 0)
            let room = try Pressroom(workspace)
            let tessellator = Tessellator(cluster: try await KubeCommand.cluster(), engine: DockerEngine(socketPath: EngineLocator.socketPath))
            let ref = try ref ?? room.origamist.activeFlap(of: room.sheet).name
            let id = String(UUID().uuidString.prefix(6)).lowercased()
            let tessellation = try Tessellator.render(
                project: room.sheet.name, sheetID: room.sheet.id, flap: UUID(), branch: ref,
                pattern: try room.origamist.pattern(at: ref, in: room.sheet),
                secrets: SandboxSecretStore(base: MemorySecretStore(), generate: true),
                sources: room.sources, sharedFolders: EngineLocator.sharedFolders(), active: false, sandbox: id)
            print("bac à sable \(id) (\(ref)) → namespace \(tessellation.namespace)")
            try await tessellator.up(tessellation, sheetID: room.sheet.id) { print(Style.dim("  \($0)")) }
            for published in tessellation.published {
                for port in published.ports { print("  \(published.service) : http://localhost:\(port)") }
            }
            if wait > 0 { try await KubeCommand.waitReady(tessellator, namespace: tessellation.namespace, seconds: wait) }
            print(Style.dim("  origami kube sandbox down \(id)"))
        }
    }

    struct SandboxDown: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "down", abstract: "Détruire un bac à sable (son namespace et ses données).")
        @Argument(help: "Identifiant du bac à sable (origami kube sandbox list).") var id: String

        func run() async throws {
            guard id.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil else {
                throw ValidationError("Identifiant invalide : \(id)")
            }
            let tessellator = Tessellator(cluster: try await KubeCommand.cluster(), engine: DockerEngine(socketPath: EngineLocator.socketPath))
            try await tessellator.down(namespace: "origami-sandbox-\(id)")
            print("bac à sable \(id) détruit")
        }
    }

    struct SandboxList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Lister les bacs à sable du cluster.")

        func run() async throws {
            let tessellator = Tessellator(cluster: try await KubeCommand.cluster(), engine: DockerEngine(socketPath: EngineLocator.socketPath))
            let sandboxes = try await tessellator.sandboxes()
            guard !sandboxes.isEmpty else { return print("Aucun bac à sable sur le cluster.") }
            for sandbox in sandboxes {
                print("\(sandbox.namespace.replacingOccurrences(of: "origami-sandbox-", with: ""))  \(sandbox.project)  \(sandbox.branch)")
            }
        }
    }

    /// Attend que les services soient prêts ; signale ceux qui ne le sont pas à l'échéance.
    static func waitReady(_ tessellator: Tessellator, namespace: String, seconds: Int) async throws {
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        var services = try await tessellator.status(namespace: namespace)
        while services.contains(where: { !$0.ready }), Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            services = try await tessellator.status(namespace: namespace)
        }
        let waiting = services.filter { !$0.ready }
        if waiting.isEmpty {
            print(Style.green("  ✓ ") + "\(services.count) service(s) prêt(s)")
        } else {
            print(Style.dim("  pas encore prêts : \(waiting.map { "\($0.service) (\($0.detail))" }.joined(separator: ", "))"))
            print(Style.dim("  kubectl --context origami -n \(namespace) get pods"))
        }
    }
}
