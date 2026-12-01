import Foundation
import OrigamiBranching
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// Instantanés de données (PRD §23.2, D2) : figer les volumes d'une branche en marche, rattachés à son
/// commit ; les remettre en place ; démarrer une nouvelle branche dessus. Même logique que
/// `origami snapshot`, `restore --with-data` et `checkout -b … --with-data`.
extension PressDesk {
    /// Fige les volumes d'une branche en marche. Retourne l'instantané, ou nil (erreur signalée).
    @discardableResult
    func snapshot(_ flap: Flap, in sheet: Sheet, message: String, table: FoldingTable, desk: EngineDesk) async -> Imprint? {
        guard let engine = desk.engine, let origamist = table.origamist, !isBusy(sheet) else { return nil }
        let press = Self.press(engine)
        let id = UUID()
        do {
            let pattern = try origamist.pattern(at: flap.name, in: sheet)
            let names = Dictionary(pattern.facets.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let outcome = try await press.imprint(id: id, sheetID: sheet.id, flapID: flap.id, facetNames: names)
            guard !outcome.layers.isEmpty else {
                failure = Failure(title: "Aucune donnée à figer",
                                  message: (["La branche \(flap.name) doit être démarrée et avoir des volumes."] + outcome.skipped).joined(separator: "\n"))
                return nil
            }
            do {
                let imprint = try origamist.recordImprint(id: id, of: flap, in: sheet, message: message, layers: outcome.layers)
                table.noteImprintsChanged()
                return imprint
            } catch {
                try? await press.discard(Imprint(id: id, sheetID: sheet.id, flapID: flap.id, creaseID: flap.headCreaseID,
                                                 message: message, author: "", layers: outcome.layers))
                throw error
            }
        } catch ImprintError.unsupported {
            failure = Failure(title: "Instantanés indisponibles",
                              message: "Le moteur doit être à jour, avec son disque des volumes en btrfs (redémarrez le moteur).")
        } catch {
            failure = Failure(title: "Instantané impossible", message: error.localizedDescription)
        }
        return nil
    }

    /// Remet les données d'un instantané dans les volumes d'une branche, puis redémarre ce qui tournait.
    func restore(_ imprint: Imprint, on flap: Flap, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async -> [String] {
        guard let engine = desk.engine, let origamist = table.origamist, !isBusy(sheet) else { return [] }
        let press = Self.press(engine)
        let running = desk.runningFlaps(sheet: sheet.id)
        do {
            let outcome = try await press.restore(imprint, sheetID: sheet.id, flapID: flap.id)
            if !outcome.restored.isEmpty {
                try origamist.recordImprintRestore(imprint, on: flap, in: sheet, volumes: outcome.restored)
            }
            if !running.isEmpty { await apply(running, in: sheet, table: table, desk: desk) }
            return outcome.skipped
        } catch {
            failure = Failure(title: "Restauration des données impossible", message: error.localizedDescription)
            await desk.refreshContainers()
            return []
        }
    }

    /// Crée une branche depuis le commit de l'instantané et la démarre sur ses données figées.
    func branch(named name: String, from imprint: Imprint, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async {
        guard let origamist = table.origamist, !isBusy(sheet) else { return }
        do {
            let flap = try origamist.createFlap(named: name, in: sheet, from: imprint.creaseID.uuidString)
            table.reload()
            let layers = Dictionary(imprint.layers.map { ($0.facetID, $0.subvolume) }, uniquingKeysWith: { first, _ in first })
            await apply(desk.runningFlaps(sheet: sheet.id).union([flap.id]), in: sheet, table: table, desk: desk,
                        imprinted: layers, receiving: flap.id)
            try origamist.recordImprintRestore(imprint, on: flap, in: sheet, volumes: imprint.layers.map(\.facetName))
            table.select(flap: flap)
        } catch {
            failure = Failure(title: "Création de la branche impossible", message: error.localizedDescription)
        }
    }

    /// Supprime un instantané et ses sous-volumes.
    func discard(_ imprint: Imprint, in sheet: Sheet, table: FoldingTable, desk: EngineDesk) async {
        guard let engine = desk.engine, let origamist = table.origamist else { return }
        do {
            try await Self.press(engine).discard(imprint)
            try origamist.forgetImprint(imprint, in: sheet)
            table.noteImprintsChanged()
        } catch {
            failure = Failure(title: "Suppression de l'instantané impossible", message: error.localizedDescription)
        }
    }

    /// Taille propre d'un instantané (blocs qu'il est seul à retenir), lue dans la VM.
    func exclusiveBytes(of imprint: Imprint, desk: EngineDesk) async -> Int64? {
        guard let engine = desk.engine else { return nil }
        return await Self.press(engine).exclusiveBytes(of: imprint)
    }
}
