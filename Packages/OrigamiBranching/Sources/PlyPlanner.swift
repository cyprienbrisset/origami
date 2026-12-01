import Foundation
import OrigamiCore
import OrigamiDomain

/// Un pli : une instance en marche d'une face, partagée par une ou plusieurs branches.
/// Un pli commun sert plusieurs branches ; un pli supérieur n'en sert qu'une.
public struct Ply: Hashable, Sendable, Identifiable {
    public let facetID: UUID
    public let facetName: String
    public let kind: FacetKind
    /// Empreinte de la version de la face (configuration + dépendances résolues).
    public let fingerprint: String
    /// Branches servies par cette instance, triées.
    public let flaps: [UUID]
    public let stateful: Bool

    public var id: String { "\(facetID.uuidString)-\(flaps.map(\.uuidString).joined(separator: ","))" }
    public var isShared: Bool { flaps.count > 1 }
}

/// Plan d'exécution de plusieurs branches d'une même feuille.
public struct PlyPlan: Sendable {
    public let plies: [Ply]
    /// Nombre d'instances si chaque branche faisait tourner tous ses services.
    public let naiveInstances: Int

    public var instances: Int { plies.count }
    public var savedInstances: Int { naiveInstances - instances }

    /// Plis qui servent une branche donnée.
    public func plies(for flap: UUID) -> [Ply] {
        plies.filter { $0.flaps.contains(flap) }
    }
}

/// Découpe des branches en couches : ce qui est identique tourne une seule fois (pli commun),
/// seul ce qui diverge est dupliqué (pli supérieur).
///
/// Règles :
/// 1. Deux branches partagent une face si sa configuration est identique **et** si toutes ses
///    dépendances sont elles-mêmes partagées par ces mêmes branches (même instance).
/// 2. Une face avec état (volume monté) n'est partagée que si tous les services qui en dépendent
///    sont partagés par le même groupe de branches, ou si elle est déclarée `sharing: shared`.
///    Sinon une branche de travail écrirait dans les données d'une autre.
/// 3. Une face déclarée `sharing: isolated` n'est jamais partagée.
/// 4. Un volume épinglé à une branche (ses données viennent d'un instantané : restauration,
///    `checkout -b … --with-data`) n'est jamais partagé, même à configuration identique : ses
///    données ont divergé de celles des autres branches.
public enum PlyPlanner {
    /// - Parameter pinned: pour chaque branche, les faces volume dont les données lui sont propres.
    public static func plan(_ patterns: [UUID: CreasePattern], pinned: [UUID: Set<UUID>] = [:]) -> PlyPlan {
        let flaps = patterns.keys.sorted { $0.uuidString < $1.uuidString }
        var naive = 0
        // Faces présentes dans chaque branche.
        var facets: [UUID: [UUID: Facet]] = [:] // identité → branche → face
        for flap in flaps {
            for facet in patterns[flap]!.facets {
                facets[facet.id, default: [:]][flap] = facet
                naive += 1
            }
        }

        // Partition des branches pour chaque face : l'étiquette d'une branche est l'ensemble des
        // branches qui partagent la même instance. Départ : même configuration (et pas `isolated`).
        var label: [UUID: [UUID: String]] = [:] // identité → branche → étiquette
        func relabel(_ identity: UUID, by key: (UUID) -> String) -> Bool {
            guard let byFlap = facets[identity] else { return false }
            let groups = Dictionary(grouping: byFlap.keys, by: key)
            var changed = false
            for members in groups.values {
                let name = members.map(\.uuidString).sorted().joined(separator: ",")
                for flap in members where label[identity]?[flap] != name {
                    label[identity, default: [:]][flap] = name
                    changed = true
                }
            }
            return changed
        }
        for (identity, byFlap) in facets {
            _ = relabel(identity) { flap in
                let facet = byFlap[flap]!
                let alone = sharingPolicy(facet) == "isolated" || pinned[flap]?.contains(identity) == true
                return ownFingerprint(facet) + (alone ? flap.uuidString : "")
            }
        }

        // Raffinement jusqu'au point fixe. Les groupes ne peuvent que se scinder (l'étiquette
        // précédente fait partie de la clé), donc l'algorithme termine, même avec des cycles
        // entre une base de données et ses consommateurs.
        let dependents = reverseDependencies(patterns)
        var changed = true
        while changed {
            changed = false
            for (identity, byFlap) in facets {
                let refined = relabel(identity) { flap in
                    let facet = byFlap[flap]!
                    var key = label[identity]![flap]!
                    for dependency in facet.dependencies.sorted(by: { $0.uuidString < $1.uuidString }) {
                        key += "|d:" + (label[dependency]?[flap] ?? "absent")
                    }
                    if isStateful(facet), sharingPolicy(facet) != "shared" {
                        for consumer in (dependents[flap]?[identity] ?? []).sorted(by: { $0.uuidString < $1.uuidString }) {
                            key += "|c:" + (label[consumer]?[flap] ?? "absent")
                        }
                    }
                    return key
                }
                changed = changed || refined
            }
        }

        var plies: [Ply] = []
        for (identity, byFlap) in facets {
            let grouped = Dictionary(grouping: byFlap.keys, by: { label[identity]![$0]! })
            for (_, members) in grouped {
                let sample = byFlap[members[0]]!
                plies.append(Ply(
                    facetID: identity,
                    facetName: sample.name,
                    kind: sample.kind,
                    fingerprint: ownFingerprint(sample),
                    flaps: members.sorted { $0.uuidString < $1.uuidString },
                    stateful: isStateful(sample)
                ))
            }
        }
        plies.sort { ($0.kind.rawValue, $0.facetName, $0.flaps.count) < ($1.kind.rawValue, $1.facetName, $1.flaps.count) }
        return PlyPlan(plies: plies, naiveInstances: naive)
    }

    /// Empreinte de la face seule (type, nom, spec) — sans ses dépendances.
    static func ownFingerprint(_ facet: Facet) -> String {
        let spec = (try? CanonicalJSON.encode(facet.spec)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Digest.sha256("\(facet.kind.rawValue)/\(facet.name)/\(spec)")
    }

    /// Une face a un état si c'est un volume, ou si elle monte un volume ou un dossier de l'hôte
    /// en écriture (voir `Mount`).
    static func isStateful(_ facet: Facet) -> Bool {
        if facet.kind == .volume || facet.kind == .persistentVolumeClaim || facet.kind == .statefulSet { return true }
        return facet.mounts.values.contains(where: Mount.isWritable)
    }

    /// `spec.sharing` : `shared` (données communes assumées), `isolated` (jamais partagée) ou absent.
    static func sharingPolicy(_ facet: Facet) -> String? {
        facet.spec.objectValue?["sharing"]?.stringValue
    }

    /// Pour chaque branche : face → toutes les faces qui en dépendent, directement ou non.
    /// Un service avec état doit tenir compte de tous ses consommateurs, même indirects.
    /// Une face déclarée `sharing: shared` fait frontière : elle accepte le partage pour ses
    /// propres consommateurs, on ne remonte pas au-delà.
    private static func reverseDependencies(_ patterns: [UUID: CreasePattern]) -> [UUID: [UUID: Set<UUID>]] {
        var result: [UUID: [UUID: Set<UUID>]] = [:]
        for (flap, pattern) in patterns {
            var direct: [UUID: Set<UUID>] = [:]
            for facet in pattern.facets {
                for dependency in facet.dependencies { direct[dependency, default: []].insert(facet.id) }
            }
            let byID = pattern.facetsByID
            for facet in pattern.facets {
                var seen = Set<UUID>()
                var queue = Array(direct[facet.id] ?? [])
                while let next = queue.popLast() {
                    guard seen.insert(next).inserted else { continue }
                    if let consumer = byID[next], sharingPolicy(consumer) == "shared" { continue }
                    queue += direct[next] ?? []
                }
                seen.remove(facet.id)
                result[flap, default: [:]][facet.id] = seen
            }
        }
        return result
    }
}
