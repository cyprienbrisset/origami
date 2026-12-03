import Foundation
import Observation
import OrigamiBranching
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Secrets à saisir avant de pouvoir démarrer des branches.
struct SecretRequest: Identifiable {
    let id = UUID()
    let project: String
    let names: [String]
    let sheet: Sheet
    let running: Set<UUID>
}

/// Le pupitre de la presse : démarre et arrête les branches d'un projet en mutualisant les plis.
@MainActor
@Observable
final class PressDesk {
    private(set) var busy: Set<UUID> = []
    var secretRequest: SecretRequest?
    var failure: Failure?

    private let secrets = KeychainSecretStore()

    func isBusy(_ sheet: Sheet) -> Bool { busy.contains(sheet.id) }

    /// La presse avec l'agent invité s'il est joignable : volumes copie-à-l'écriture (btrfs),
    /// instantanés de données. Sans lui, volumes Docker ordinaires et copie complète.
    static func press(_ engine: any ContainerEngine) -> Press {
        Press(engine: engine, desk: SocketWorkshopDesk.standard())
    }

    /// Plan de plis (sans secrets) des branches en marche, pour l'affichage.
    func plies(for sheet: Sheet, running: Set<UUID>, table: FoldingTable) -> PlyPlan? {
        guard !running.isEmpty, let patterns = table.patterns(of: running, in: sheet) else { return nil }
        return PlyPlanner.plan(patterns)
    }

    func start(_ flap: Flap, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async {
        await apply(desk.runningFlaps(sheet: sheet.id).union([flap.id]), in: sheet, table: table, desk: desk)
    }

    func stop(_ flap: Flap, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async {
        await apply(desk.runningFlaps(sheet: sheet.id).subtracting([flap.id]), in: sheet, table: table, desk: desk)
    }

    /// - Parameters:
    ///   - imprinted: sous-volumes d'un instantané dont partent les volumes à créer ;
    ///   - receiving: branche qui reçoit ces données (ses volumes sont épinglés, jamais mutualisés).
    func apply(_ running: Set<UUID>, in sheet: Sheet, table: FoldingTable, desk: EngineDesk,
               imprinted: [UUID: String] = [:], receiving: UUID? = nil) async {
        guard let engine = desk.engine, !busy.contains(sheet.id) else { return }
        busy.insert(sheet.id)
        defer { busy.remove(sheet.id) }
        let press = Self.press(engine)
        do {
            if running.isEmpty {
                try await press.stopAll(sheetID: sheet.id)
            } else {
                guard let patterns = table.patterns(of: running, in: sheet) else { return }
                let names = Dictionary(uniqueKeysWithValues: table.flaps(of: sheet).filter { running.contains($0.id) }.map { ($0.id, $0.name) })
                var pinned = try await press.pinned(sheetID: sheet.id)
                if let receiving { pinned[receiving, default: []].formUnion(imprinted.keys) }
                // Dépôts du projet : sans eux, un service construit depuis son code ne démarrait pas.
                // Le plan lit les dépôts (empreinte des contextes de construction) : hors du fil principal.
                let (sources, secrets, active, shared) = (table.sources(of: sheet), secrets, sheet.activeFlapID, EngineLocator.sharedFolders())
                let plan = try await Task.detached {
                    try PressPlan.make(project: sheet.name, sheetID: sheet.id, flaps: names, active: active, patterns: patterns,
                                       secrets: secrets, sources: sources, pinned: pinned, sharedFolders: shared)
                }.value
                try await press.apply(plan, imprinted: imprinted)
            }
        } catch let missing as MissingSecrets {
            secretRequest = SecretRequest(project: PressPlan.dns(sheet.name), names: missing.names, sheet: sheet, running: running)
        } catch {
            failure = Failure(title: "Démarrage des branches impossible", message: error.localizedDescription)
        }
        await desk.refreshContainers()
    }

    // MARK: Kubernetes

    /// Déploie une branche sur le cluster Kubernetes de la VM, dans son namespace (comme `origami kube up`).
    func deploy(_ flap: Flap, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async {
        guard let engine = desk.engine, !busy.contains(sheet.id) else { return }
        busy.insert(sheet.id)
        defer { busy.remove(sheet.id) }
        do {
            guard let guest = SocketWorkshopDesk.standard(), try await guest.kubeState().ready else {
                failure = Failure(title: "Kubernetes indisponible",
                                  message: "Activez Kubernetes dans Réglages › Kubernetes, puis redémarrez le moteur ; le cluster met environ une minute à démarrer.")
                return
            }
            guard let pattern = table.patterns(of: [flap.id], in: sheet)?[flap.id] else { return }
            let (sources, secrets, shared) = (table.sources(of: sheet), secrets, EngineLocator.sharedFolders())
            let isActive = sheet.activeFlapID == flap.id
            let tessellation = try await Task.detached {
                try Tessellator.render(project: sheet.name, sheetID: sheet.id, flap: flap.id, branch: flap.name, pattern: pattern,
                                       secrets: secrets, sources: sources, sharedFolders: shared, active: isActive)
            }.value
            let tessellator = Tessellator(cluster: try await ClusterDesk.standard(desk: guest), engine: engine)
            try await tessellator.up(tessellation, sheetID: sheet.id)
            deployed[sheet.id, default: []].insert(flap.id)
        } catch let missing as MissingSecrets {
            failure = Failure(title: "Secrets à renseigner", message: "Démarrez d'abord la branche avec Docker pour les saisir : \(missing.names.joined(separator: ", ")).")
        } catch {
            failure = Failure(title: "Déploiement sur Kubernetes impossible", message: error.localizedDescription)
        }
    }

    /// Retire une branche du cluster (son namespace et les données de ses volumes).
    func undeploy(_ flap: Flap, in sheet: Sheet, desk: EngineDesk) async {
        guard let engine = desk.engine, let guest = SocketWorkshopDesk.standard() else { return }
        do {
            let tessellator = Tessellator(cluster: try await ClusterDesk.standard(desk: guest), engine: engine)
            try await tessellator.down(namespace: Tessellator.namespace(project: sheet.name, branch: flap.name))
            deployed[sheet.id]?.remove(flap.id)
        } catch {
            failure = Failure(title: "Retrait de Kubernetes impossible", message: error.localizedDescription)
        }
    }

    /// Branches déployées sur Kubernetes depuis l'app (pendant cette session).
    private(set) var deployed: [UUID: Set<UUID>] = [:]

    /// Endort une branche : ses conteneurs propres sont gelés, sa mémoire part vers zram ; une connexion
    /// sur un port publié la réveille.
    func sleep(_ flap: Flap, in sheet: Sheet, desk: EngineDesk) async {
        await rest(flap, in: sheet, desk: desk, wake: false)
    }

    func wake(_ flap: Flap, in sheet: Sheet, desk: EngineDesk) async {
        await rest(flap, in: sheet, desk: desk, wake: true)
    }

    private func rest(_ flap: Flap, in sheet: Sheet, desk: EngineDesk, wake: Bool) async {
        guard let engine = desk.engine, !busy.contains(sheet.id) else { return }
        busy.insert(sheet.id)
        defer { busy.remove(sheet.id) }
        let press = Self.press(engine)
        do {
            if wake { try await press.wake(flaps: [flap.id], sheetID: sheet.id) }
            else { try await press.sleep(flaps: [flap.id], sheetID: sheet.id) }
        } catch {
            failure = Failure(title: wake ? "Réveil impossible" : "Mise en veille impossible", message: error.localizedDescription)
        }
        await desk.refreshContainers()
    }

    /// Enregistre les secrets saisis dans le Keychain puis relance le démarrage demandé.
    func provide(_ values: [String: String], for request: SecretRequest, table: FoldingTable, desk: EngineDesk) async {
        do {
            for (name, value) in values where !value.isEmpty {
                try secrets.store(value, project: request.project, name: name)
            }
        } catch {
            failure = Failure(title: "Enregistrement du secret impossible", message: error.localizedDescription)
            return
        }
        secretRequest = nil
        await apply(request.running, in: request.sheet, table: table, desk: desk)
    }
}
