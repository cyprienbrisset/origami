import Foundation
import OrigamiCore
import OrigamiDomain
import OrigamiEngine

/// Bilan d'une prise ou d'une restauration d'empreinte.
public struct ImprintOutcome: Sendable, Equatable {
    /// Couches figées (prise) ou services restaurés (noms des volumes).
    public var layers: [Imprint.Layer] = []
    public var restored: [String] = []
    /// Volumes laissés de côté, avec la raison.
    public var skipped: [String] = []
    public var notes: [String] = []
}

public enum ImprintError: Error, LocalizedError, Equatable {
    case unsupported

    public var errorDescription: String? {
        "Instantanés de données indisponibles : il faut le moteur à jour (agent invité) et le disque des volumes en btrfs."
    }
}

/// Empreintes (PRD §23.2, D2) : instantanés en lecture seule des volumes d'une branche, et restauration.
extension Press {
    /// Fige les volumes d'une branche (propres ou partagés) en sous-volumes en lecture seule.
    /// Les bases en marche reçoivent d'abord un point de contrôle (voir `quiesce`).
    public func imprint(id: UUID, sheetID: UUID, flapID: UUID, facetNames: [UUID: String]) async throws -> ImprintOutcome {
        guard let store = await subvolumeStore() else { throw ImprintError.unsupported }
        var outcome = ImprintOutcome()
        let volumes = try await volumes(sheetID: sheetID, flapID: flapID)
        do {
            for (facet, volume) in volumes.sorted(by: { $0.value.name < $1.value.name }) {
                let facetName = facetNames[facet] ?? volume.name
                guard let subvolume = volume.labels[Self.subvolumeLabel] else {
                    outcome.skipped.append("\(facetName) : volume créé avant les volumes copie-à-l'écriture")
                    continue
                }
                if let note = await quiesce(volume: volume.name) { outcome.notes.append(note) }
                let name = Imprint.subvolumeName(imprint: id, facetName: facetName)
                try await store.desk.snapshotSubvolume(subvolume, to: name, readOnly: true)
                outcome.layers.append(Imprint.Layer(facetID: facet, facetName: facetName, volume: volume.name, subvolume: name))
            }
        } catch {
            for layer in outcome.layers { try? await store.desk.deleteSubvolume(layer.subvolume) }
            throw error
        }
        return outcome
    }

    /// Remet les volumes d'une branche dans l'état d'une empreinte. Les conteneurs qui les montent
    /// sont retirés (la presse les recrée ensuite). Chaque volume repart d'un nouvel instantané
    /// accessible en écriture ; l'ancien sous-volume n'est supprimé qu'une fois le nouveau en place.
    /// Un volume partagé avec d'autres branches n'est jamais touché.
    public func restore(_ imprint: Imprint, sheetID: UUID, flapID: UUID) async throws -> ImprintOutcome {
        guard let store = await subvolumeStore() else { throw ImprintError.unsupported }
        var outcome = ImprintOutcome()
        let current = try await volumes(sheetID: sheetID, flapID: flapID)
        for layer in imprint.layers {
            guard let volume = current[layer.facetID] else {
                outcome.skipped.append("\(layer.facetName) : la branche n'a pas ce volume (la démarrer une fois)")
                continue
            }
            let flaps = (volume.labels[PressPlan.flapsLabel] ?? "").split(separator: ",").map(String.init)
            guard flaps == [flapID.uuidString] else {
                outcome.skipped.append("\(layer.facetName) : volume partagé avec d'autres branches, non restauré")
                continue
            }
            guard store.existing.contains(layer.subvolume) else {
                outcome.skipped.append("\(layer.facetName) : instantané introuvable dans la VM")
                continue
            }
            let suffix = UUID().uuidString.prefix(6).lowercased()
            let fresh = Self.subvolumeName(for: "\(volume.name)-r\(suffix)")
            try await store.desk.snapshotSubvolume(layer.subvolume, to: fresh)
            do {
                try await removeContainers(mounting: volume.name, sheetID: sheetID)
                try await engine.removeVolume(volume.name)
                var labels = volume.labels
                labels[Self.subvolumeLabel] = fresh
                labels[PressPlan.pinnedLabel] = "1"
                try await engine.createVolume(name: volume.name, labels: labels, options: Self.bindOptions(store.root, fresh))
            } catch {
                try? await store.desk.deleteSubvolume(fresh)
                throw error
            }
            if let old = volume.labels[Self.subvolumeLabel] { try? await store.desk.deleteSubvolume(old) }
            outcome.restored.append(layer.facetName)
        }
        return outcome
    }

    /// Supprime les sous-volumes d'une empreinte (ceux déjà absents sont ignorés).
    public func discard(_ imprint: Imprint) async throws {
        guard let store = await subvolumeStore() else { throw ImprintError.unsupported }
        for layer in imprint.layers where store.existing.contains(layer.subvolume) {
            try await store.desk.deleteSubvolume(layer.subvolume)
        }
    }

    /// Octets propres à une empreinte (somme des octets exclusifs de ses couches), si mesurable.
    public func exclusiveBytes(of imprint: Imprint) async -> Int64? {
        guard let desk else { return nil }
        var total: Int64 = 0
        for layer in imprint.layers {
            guard let usage = try? await desk.subvolumeUsage(layer.subvolume) else { return nil }
            total += usage.exclusive
        }
        return total
    }

    /// Retire les conteneurs d'une feuille qui montent un volume.
    func removeContainers(mounting volume: String, sheetID: UUID) async throws {
        for container in try await engine.containers() where container.labels["dev.origami.sheet"] == sheetID.uuidString {
            let mounts = (try? await engine.inspect(container: container.id))?.objectValue?["Mounts"]?.arrayValue ?? []
            if mounts.contains(where: { $0.objectValue?["Name"]?.stringValue == volume }) {
                try await engine.remove(container: container.id)
            }
        }
    }
}

// MARK: - Nettoyage

extension Press {
    /// Sous-volumes que plus aucun volume Docker ne référence (`dev.origami.subvolume`) : laissés par
    /// un `docker volume rm` fait à la main, ou par un arrêt brutal entre deux étapes. Les instantanés
    /// de données (`imprint-…`) ne sont jamais concernés : ils appartiennent au catalogue.
    public func orphanSubvolumes() async throws -> [String] {
        guard let store = await subvolumeStore() else { throw ImprintError.unsupported }
        // Les volumes sont lus après les sous-volumes : un volume créé entre les deux protège le sien.
        let referenced = Set(try await engine.volumes().compactMap { $0.labels[Self.subvolumeLabel] })
        return store.existing.filter { !referenced.contains($0) && !$0.hasPrefix("imprint-") }.sorted()
    }

    /// Supprime les sous-volumes orphelins (à lancer quand aucune branche n'est en train de démarrer).
    /// Retourne les noms supprimés et l'espace qu'ils occupaient en propre (s'il a pu être lu).
    public func pruneSubvolumes(dryRun: Bool = false) async throws -> (names: [String], exclusiveBytes: Int64) {
        guard let store = await subvolumeStore() else { throw ImprintError.unsupported }
        let orphans = try await orphanSubvolumes()
        var bytes: Int64 = 0
        for name in orphans {
            bytes += (try? await store.desk.subvolumeUsage(name).exclusive) ?? 0
            if !dryRun { try await store.desk.deleteSubvolume(name) }
        }
        return (orphans, bytes)
    }
}
