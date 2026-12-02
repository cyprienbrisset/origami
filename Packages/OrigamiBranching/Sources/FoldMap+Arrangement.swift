import Foundation

/// Formes du schéma : la disposition qui convient dépend du projet. Un flux d'appels se lit en
/// colonnes, un service central entouré de ses dépendances en étoile, un petit groupe très lié en
/// cercle, un maillage dense en constellation. `automatic` les calcule toutes et garde celle dont
/// les liens se croisent le moins et passent le moins sous des cartes.
extension FoldMap {
    public enum Arrangement: String, Codable, CaseIterable, Sendable {
        case automatic, columns, star, circle, constellation

        public var title: String {
            switch self {
            case .automatic: "Automatique"
            case .columns: "Colonnes"
            case .star: "Étoile"
            case .circle: "Cercle"
            case .constellation: "Constellation"
            }
        }
    }

    /// Taille d'une carte pour les calculs (coin haut gauche en `x`, `y`).
    static func cardSize(_ kind: Node.Kind) -> (width: Double, height: Double) {
        switch kind {
        case .service, .datastore: (220, 84)
        case .mac: (170, 74)
        case .volume, .secret: (180, 38)
        }
    }

    /// La carte disposée selon `arrangement` ; pour `automatic`, la forme choisie est renvoyée aussi.
    /// - Parameter columns: disposition en colonnes à utiliser (l'app répartit les colonnes trop hautes).
    public func arranged(_ arrangement: Arrangement, columns: FoldMap? = nil) -> (map: FoldMap, chosen: Arrangement) {
        let columns = columns ?? self
        guard arrangement == .automatic else { return (arrangement == .columns ? columns : shaped(arrangement), arrangement) }
        // Peu de cartes : les colonnes suffisent et restent les plus familières.
        guard nodes.count > 6 else { return (columns, .columns) }
        let candidates: [Arrangement] = [.columns, .star, .circle, .constellation]
        var best = (map: columns, chosen: Arrangement.columns, score: Double.infinity)
        for candidate in candidates {
            let map = candidate == .columns ? columns : shaped(candidate)
            // Les colonnes gagnent les égalités : à score voisin, la forme la plus sage. Une forme plus
            // étendue que les colonnes croise forcément moins ; elle paie la place qu'elle prend.
            let spread = max(0, map.area / max(columns.area, 1) - 1)
            let score = map.clutter() * (candidate == .columns ? 0.85 : 1) + spread * Double(edges.count) / 4
            if score < best.score { best = (map, candidate, score) }
        }
        return (best.map, best.chosen)
    }

    func shaped(_ arrangement: Arrangement) -> FoldMap {
        switch arrangement {
        case .automatic, .columns: self
        case .star: star()
        case .circle: circle()
        case .constellation: constellation()
        }
    }

    // MARK: Mesure

    /// Surface occupée par les cartes (rectangle englobant), en points carrés.
    public var area: Double {
        let right = nodes.map { $0.x + Self.cardSize($0.kind).width }.max() ?? 0
        let bottom = nodes.map { $0.y + Self.cardSize($0.kind).height }.max() ?? 0
        let left = nodes.map(\.x).min() ?? 0, top = nodes.map(\.y).min() ?? 0
        return (right - left) * (bottom - top)
    }

    /// Encombrement : croisements de liens, et liens qui passent sous une carte (plus gênants).
    public func clutter() -> Double {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        func center(_ node: Node) -> (Double, Double) {
            let size = Self.cardSize(node.kind)
            return (node.x + size.width / 2, node.y + size.height / 2)
        }
        let segments: [(a: (Double, Double), b: (Double, Double), ends: Set<String>)] = edges.compactMap { edge in
            guard edge.from != edge.to, let from = byID[edge.from], let to = byID[edge.to] else { return nil }
            return (center(from), center(to), [edge.from, edge.to])
        }
        func cross(_ p: (Double, Double), _ q: (Double, Double), _ r: (Double, Double), _ s: (Double, Double)) -> Bool {
            func orientation(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double)) -> Double {
                (b.0 - a.0) * (c.1 - a.1) - (b.1 - a.1) * (c.0 - a.0)
            }
            let d1 = orientation(r, s, p), d2 = orientation(r, s, q), d3 = orientation(p, q, r), d4 = orientation(p, q, s)
            return (d1 * d2 < 0) && (d3 * d4 < 0)
        }
        var score = 0.0
        for i in segments.indices {
            for j in segments.indices where j > i && segments[i].ends.isDisjoint(with: segments[j].ends) {
                if cross(segments[i].a, segments[i].b, segments[j].a, segments[j].b) { score += 1 }
            }
        }
        // Lien qui traverse une autre carte : il se lit mal, il compte double.
        for segment in segments {
            for node in nodes where !segment.ends.contains(node.id) {
                let size = Self.cardSize(node.kind)
                let corners = [(node.x, node.y), (node.x + size.width, node.y),
                               (node.x + size.width, node.y + size.height), (node.x, node.y + size.height)]
                let crossesSide = (0..<4).contains { cross(segment.a, segment.b, corners[$0], corners[($0 + 1) % 4]) }
                if crossesSide { score += 2 }
            }
        }
        return score
    }

    // MARK: Formes

    /// Étoile : le nœud le plus relié au centre, ses voisins en premier anneau, le reste au-delà.
    func star() -> FoldMap {
        let degree = degrees()
        guard let hub = nodes.filter({ $0.kind == .service || $0.kind == .datastore })
            .max(by: { (degree[$0.id] ?? 0, $1.name) < (degree[$1.id] ?? 0, $0.name) }) else { return self }
        let neighbours = Set(adjacency()[hub.id] ?? [])
        let inner = ordered(nodes.filter { neighbours.contains($0.id) }.map(\.id))
        let outer = ordered(nodes.filter { $0.id != hub.id && !neighbours.contains($0.id) }.map(\.id))
        var positions: [String: (Double, Double)] = [hub.id: (0, 0)]
        let innerRadius = ring(for: inner.count, minimum: 300)
        place(inner, radius: innerRadius, into: &positions)
        // L'anneau extérieur suit l'angle moyen des voisins déjà placés.
        place(outer, radius: max(innerRadius + 260, ring(for: outer.count, minimum: innerRadius + 260)),
              into: &positions, following: true)
        return positioned(positions)
    }

    /// Cercle : toutes les cartes sur un anneau, dans l'ordre qui rapproche les cartes liées.
    func circle() -> FoldMap {
        var positions: [String: (Double, Double)] = [:]
        let order = ordered(nodes.map(\.id))
        place(order, radius: ring(for: order.count, minimum: 280), into: &positions)
        return positioned(positions)
    }

    /// Constellation : forces (attraction des cartes liées, répulsion des autres), départ en
    /// cercle pour un résultat stable d'un affichage à l'autre, puis cartes écartées sans chevauchement.
    func constellation() -> FoldMap {
        let ids = ordered(nodes.map(\.id))
        guard ids.count > 2 else { return circle() }
        var positions: [String: (Double, Double)] = [:]
        place(ids, radius: ring(for: ids.count, minimum: 280), into: &positions)
        let links = edges.filter { $0.from != $0.to && positions[$0.from] != nil && positions[$0.to] != nil }
        let ideal = 240.0
        var temperature = 120.0
        for _ in 0..<260 {
            var move = Dictionary(uniqueKeysWithValues: ids.map { ($0, (0.0, 0.0)) })
            for i in ids.indices {
                for j in ids.indices where j > i {
                    let a = positions[ids[i]]!, b = positions[ids[j]]!
                    var dx = a.0 - b.0, dy = a.1 - b.1
                    let distance = max((dx * dx + dy * dy).squareRoot(), 1)
                    if distance < 1.5 { dx = 1; dy = 0 }
                    let force = ideal * ideal / distance
                    move[ids[i]]!.0 += dx / distance * force; move[ids[i]]!.1 += dy / distance * force
                    move[ids[j]]!.0 -= dx / distance * force; move[ids[j]]!.1 -= dy / distance * force
                }
            }
            for edge in links {
                let a = positions[edge.from]!, b = positions[edge.to]!
                let dx = a.0 - b.0, dy = a.1 - b.1
                let distance = max((dx * dx + dy * dy).squareRoot(), 1)
                let force = distance * distance / ideal
                move[edge.from]!.0 -= dx / distance * force; move[edge.from]!.1 -= dy / distance * force
                move[edge.to]!.0 += dx / distance * force; move[edge.to]!.1 += dy / distance * force
            }
            // Gravité vers le centre : sans elle, les cartes peu liées partent au loin.
            for id in ids {
                let p = positions[id]!
                let distance = max((p.0 * p.0 + p.1 * p.1).squareRoot(), 1)
                let pull = distance * distance / ideal * 0.12
                move[id]!.0 -= p.0 / distance * pull
                move[id]!.1 -= p.1 / distance * pull
            }
            for id in ids {
                let (dx, dy) = move[id]!
                let length = max((dx * dx + dy * dy).squareRoot(), 0.01)
                positions[id]!.0 += dx / length * min(length, temperature)
                positions[id]!.1 += dy / length * min(length, temperature)
            }
            temperature = max(temperature * 0.97, 2)
        }
        // Feuilles (un volume, une carte reliée à une seule autre) : posées contre leur voisine, du côté
        // opposé au centre, plutôt que repoussées au loin par les autres cartes.
        let adjacency = adjacency()
        let cx = positions.values.map(\.0).reduce(0, +) / Double(positions.count)
        let cy = positions.values.map(\.1).reduce(0, +) / Double(positions.count)
        for id in ids {
            guard let neighbours = adjacency[id], neighbours.count == 1, let anchor = positions[neighbours[0]],
                  (adjacency[neighbours[0]]?.count ?? 0) > 1 else { continue }
            let dx = anchor.0 - cx, dy = anchor.1 - cy
            let length = max((dx * dx + dy * dy).squareRoot(), 1)
            positions[id] = (anchor.0 + dx / length * 190, anchor.1 + dy / length * 150)
        }
        return positioned(separated(positions))
    }

    // MARK: Outils

    func degrees() -> [String: Int] {
        adjacency().mapValues(\.count)
    }

    func adjacency() -> [String: [String]] {
        var adjacency: [String: [String]] = [:]
        for edge in edges where edge.from != edge.to {
            adjacency[edge.from, default: []].append(edge.to)
            adjacency[edge.to, default: []].append(edge.from)
        }
        return adjacency.mapValues { Array(Set($0)).sorted() }
    }

    /// Ordre de parcours en largeur depuis le nœud le plus relié : les cartes liées se suivent.
    func ordered(_ ids: [String]) -> [String] {
        let wanted = Set(ids)
        let adjacency = adjacency()
        let degree = degrees()
        var seen = Set<String>()
        var result: [String] = []
        let starts = ids.sorted { (degree[$0] ?? 0, $1) > (degree[$1] ?? 0, $0) }
        for start in starts where !seen.contains(start) {
            var queue = [start]
            seen.insert(start)
            while !queue.isEmpty {
                let id = queue.removeFirst()
                result.append(id)
                for next in adjacency[id] ?? [] where wanted.contains(next) && !seen.contains(next) {
                    seen.insert(next)
                    queue.append(next)
                }
            }
        }
        return result
    }

    /// Rayon d'un anneau de `count` cartes, assez grand pour qu'elles ne se touchent pas.
    func ring(for count: Int, minimum: Double) -> Double {
        max(minimum, Double(count) * 250 / (2 * Double.pi))
    }

    func place(_ ids: [String], radius: Double, into positions: inout [String: (Double, Double)], following: Bool = false) {
        guard !ids.isEmpty else { return }
        let adjacency = adjacency()
        var angles: [(String, Double)] = []
        for (index, id) in ids.enumerated() {
            var angle = -Double.pi / 2 + 2 * Double.pi * Double(index) / Double(ids.count)
            if following {
                let placed = (adjacency[id] ?? []).compactMap { positions[$0] }.filter { $0 != (0, 0) }
                if !placed.isEmpty {
                    angle = atan2(placed.map(\.1).reduce(0, +), placed.map(\.0).reduce(0, +))
                }
            }
            angles.append((id, angle))
        }
        // Angles triés puis répartis régulièrement dans cet ordre : jamais deux cartes au même endroit.
        let sorted = following ? angles.sorted { $0.1 < $1.1 } : angles
        let start = sorted.first?.1 ?? 0
        for (index, entry) in sorted.enumerated() {
            let angle = start + 2 * Double.pi * Double(index) / Double(sorted.count)
            positions[entry.0] = (radius * cos(angle), radius * sin(angle))
        }
    }

    /// Écarte les cartes qui se chevauchent (rectangles et marge), quelques passes suffisent.
    func separated(_ positions: [String: (Double, Double)]) -> [String: (Double, Double)] {
        var positions = positions
        let kinds = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.kind) })
        let ids = positions.keys.sorted()
        for _ in 0..<60 {
            var moved = false
            for i in ids.indices {
                for j in ids.indices where j > i {
                    let a = positions[ids[i]]!, b = positions[ids[j]]!
                    let sa = Self.cardSize(kinds[ids[i]]!), sb = Self.cardSize(kinds[ids[j]]!)
                    let overlapX = (sa.width + sb.width) / 2 + 40 - abs(a.0 - b.0)
                    let overlapY = (sa.height + sb.height) / 2 + 40 - abs(a.1 - b.1)
                    guard overlapX > 0, overlapY > 0 else { continue }
                    moved = true
                    if overlapX < overlapY {
                        let push = overlapX / 2 * (a.0 <= b.0 ? -1 : 1)
                        positions[ids[i]]!.0 += push; positions[ids[j]]!.0 -= push
                    } else {
                        let push = overlapY / 2 * (a.1 <= b.1 ? -1 : 1)
                        positions[ids[i]]!.1 += push; positions[ids[j]]!.1 -= push
                    }
                }
            }
            if !moved { break }
        }
        return positions
    }

    /// Centres → coins haut gauche, ramenés à l'origine et alignés sur une grille de 10 points.
    func positioned(_ centers: [String: (Double, Double)]) -> FoldMap {
        var map = self
        let corners = Dictionary(uniqueKeysWithValues: map.nodes.compactMap { node -> (String, (Double, Double))? in
            guard let center = centers[node.id] else { return nil }
            let size = Self.cardSize(node.kind)
            return (node.id, (center.0 - size.width / 2, center.1 - size.height / 2))
        })
        let minX = corners.values.map(\.0).min() ?? 0, minY = corners.values.map(\.1).min() ?? 0
        for index in map.nodes.indices {
            guard let corner = corners[map.nodes[index].id] else { continue }
            map.nodes[index].x = ((corner.0 - minX) / 10).rounded() * 10
            map.nodes[index].y = ((corner.1 - minY) / 10).rounded() * 10
        }
        map.width = map.nodes.map(\.x).max() ?? 0
        map.height = map.nodes.map(\.y).max() ?? 0
        return map
    }
}
