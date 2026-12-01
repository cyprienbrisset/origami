import Foundation
import OrigamiCore
import OrigamiDomain

/// Le graphe des plis (DAG) : ancêtres, ancêtre commun et historique.
public struct CreaseGraph {
    private let lookup: (UUID) throws -> Crease?

    public init(lookup: @escaping (UUID) throws -> Crease?) {
        self.lookup = lookup
    }

    public init(portfolio: Portfolio) {
        self.init(lookup: portfolio.crease(id:))
    }

    public func crease(_ id: UUID) throws -> Crease {
        guard let crease = try lookup(id) else { throw OrigamiError.notFound("pli \(id)") }
        return crease
    }

    /// Le pli et tous ses ancêtres.
    public func ancestors(of id: UUID) throws -> Set<UUID> {
        var seen: Set<UUID> = []
        var queue = [id]
        while let next = queue.popLast() {
            guard seen.insert(next).inserted else { continue }
            queue += try crease(next).parentCreaseIDs
        }
        return seen
    }

    public func isAncestor(_ ancestor: UUID, of descendant: UUID) throws -> Bool {
        try ancestors(of: descendant).contains(ancestor)
    }

    /// Meilleur ancêtre commun de deux plis. En cas de plusieurs candidats
    /// (merges croisés), le plus récent est retenu.
    public func mergeBase(_ a: UUID, _ b: UUID) throws -> Crease? {
        let common = try ancestors(of: a).intersection(ancestors(of: b))
        var best = common
        for candidate in common {
            let strictAncestors = try ancestors(of: candidate).subtracting([candidate])
            best.subtract(strictAncestors)
        }
        return try best.map(crease).max { $0.createdAt < $1.createdAt }
    }

    /// Historique d'un pli, du plus récent au plus ancien.
    public func history(from id: UUID) throws -> [Crease] {
        try ancestors(of: id).map(crease).sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt
        }
    }
}
