import Foundation
import OrigamiCore
import OrigamiDomain

extension Origamist {
    /// Dépôts de code du projet (multi-repo), par nom.
    public func reams(of sheet: Sheet) throws -> [Ream] {
        try portfolio.reams(sheetID: sheet.id)
    }

    /// Remplace les dépôts du projet. Noms valides et uniques, chemins absolus.
    public func setReams(_ reams: [Ream], for sheet: Sheet) throws {
        var names = Set<String>()
        for ream in reams {
            guard Naming.isValidResourceName(ream.name), names.insert(ream.name).inserted else {
                throw OrigamiError.invalidName("dépôt « \(ream.name) » (nom invalide ou en double)")
            }
            guard ream.path.hasPrefix("/") else { throw OrigamiError.invalidName("chemin du dépôt \(ream.name) non absolu") }
            if let branch = ream.branch, !Ream.isValidRef(branch) { throw OrigamiError.invalidName("branche « \(branch) »") }
        }
        let owned = reams.map { Ream(sheetID: sheet.id, name: $0.name, path: $0.path, remote: $0.remote, branch: $0.branch, revision: $0.revision) }
        try portfolio.withTransaction {
            try portfolio.setReams(owned, sheetID: sheet.id)
            try audit("reams.set", sheet: sheet, ["repositories": reams.map(\.name).sorted().joined(separator: ",")])
        }
    }
}
