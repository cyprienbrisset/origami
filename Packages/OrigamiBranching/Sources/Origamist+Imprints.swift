import Foundation
import OrigamiCore
import OrigamiDomain

/// Empreintes : instantanés de données rattachés aux commits (PRD §23.2, D2). Le noyau ne fait que
/// les cataloguer ; la presse crée et restaure les sous-volumes.
extension Origamist {
    /// Inscrit une empreinte des données de `flap`, rattachée à sa tête.
    @discardableResult
    public func recordImprint(id: UUID = UUID(), of flap: Flap, in sheet: Sheet, message: String, layers: [Imprint.Layer]) throws -> Imprint {
        guard !layers.isEmpty else { throw OrigamiError.invalidManifest("aucune donnée à figer") }
        guard message.count <= 2_000 else { throw OrigamiError.invalidManifest("message trop long") }
        return try portfolio.withTransaction {
            let imprint = Imprint(id: id, sheetID: sheet.id, flapID: flap.id, creaseID: flap.headCreaseID, message: message,
                                  author: actor, layers: layers, createdAt: clock())
            try portfolio.insertImprint(imprint)
            try audit("imprint", sheet: sheet, [
                "imprint": imprint.shortID, "branch": flap.name,
                "commit": String(flap.headCreaseID.uuidString.prefix(8)).lowercased(),
                "volumes": layers.map(\.facetName).joined(separator: ","),
            ])
            return imprint
        }
    }

    public func imprints(in sheet: Sheet) throws -> [Imprint] {
        try portfolio.imprints(sheetID: sheet.id)
    }

    /// Empreinte désignée par son identifiant (préfixe), ou la plus récente rattachée au commit
    /// d'une référence (branche, tag, commit).
    public func imprint(_ reference: String, in sheet: Sheet) throws -> Imprint {
        let all = try imprints(in: sheet)
        let prefix = reference.lowercased()
        if prefix.count >= 4, prefix.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            let matches = all.filter { $0.id.uuidString.lowercased().hasPrefix(prefix) }
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { throw OrigamiError.invalidManifest("préfixe d'empreinte ambigu \(reference)") }
        }
        let crease = try resolve(reference, in: sheet)
        guard let imprint = all.first(where: { $0.creaseID == crease.id }) else {
            throw OrigamiError.notFound("instantané de données pour \(reference) (\(crease.shortID)) : origami snapshot")
        }
        return imprint
    }

    /// Retire une empreinte du catalogue (ses sous-volumes sont supprimés par la presse).
    public func forgetImprint(_ imprint: Imprint, in sheet: Sheet) throws {
        try portfolio.withTransaction {
            try portfolio.deleteImprint(id: imprint.id)
            try audit("imprint.delete", sheet: sheet, ["imprint": imprint.shortID])
        }
    }

    /// Inscrit au journal d'audit la restauration des données d'une empreinte.
    public func recordImprintRestore(_ imprint: Imprint, on flap: Flap, in sheet: Sheet, volumes: [String]) throws {
        try audit("imprint.restore", sheet: sheet, [
            "imprint": imprint.shortID, "branch": flap.name, "volumes": volumes.joined(separator: ","),
        ])
    }
}
