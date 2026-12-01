import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import SwiftUI

// MARK: - Modèle du schéma

/// Schéma de connexion d'une configuration (à la Railway) : les services en cartes, de gauche à
/// droite des points d'entrée vers les données, reliés par ce qui les unit réellement.
/// Calcul provisoire côté app, remplacé par le modèle du noyau quand il sera disponible.
struct ConnectionMap {
    enum NodeKind { case mac, service, volume }
    enum EdgeKind { case http, environment, dependency, volume }

    struct Node: Identifiable {
        let id: String
        let kind: NodeKind
        let facet: Facet?
        var column = 0
        var position: CGPoint = .zero
        var size: CGSize { kind == .service ? CGSize(width: 220, height: 84) : (kind == .mac ? CGSize(width: 150, height: 70) : CGSize(width: 150, height: 40)) }
    }

    struct Edge: Identifiable {
        let from: String
        let to: String
        let kind: EdgeKind
        let label: String
        var id: String { "\(from)>\(to)>\(kind)>\(label)" }
    }

    private(set) var nodes: [Node] = []
    private(set) var edges: [Edge] = []
    private(set) var size: CGSize = .zero

    init(pattern: CreasePattern) {
        let services = pattern.facets.filter { $0.kind == .container }
        let names = Set(services.map(\.name))
        let byID = Dictionary(uniqueKeysWithValues: pattern.facets.map { ($0.id, $0) })

        var nodes = services.map { Node(id: $0.name, kind: .service, facet: $0) }
        var edges: [Edge] = []

        for service in services {
            let spec = service.spec.objectValue ?? [:]
            // Ports publiés sur le Mac : le trafic arrive par là.
            for port in Self.publishedPorts(spec) {
                edges.append(Edge(from: "mac", to: service.name, kind: .http, label: ":\(port)"))
            }
            // Variables qui nomment un autre service comme hôte : postgres://db:5432, http://api:8080…
            for (key, value) in (spec["env"]?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard let text = value.stringValue else { continue }
                for (host, port) in Self.hosts(in: text) where names.contains(host) && host != service.name {
                    edges.append(Edge(from: service.name, to: host, kind: .environment, label: port.map { "\(key) :\($0)" } ?? key))
                }
            }
            // Dépendances déclarées, quand aucune variable ne les explique déjà.
            for dependency in service.dependencies.compactMap({ byID[$0] }) where dependency.kind == .container {
                if !edges.contains(where: { $0.from == service.name && $0.to == dependency.name }) {
                    edges.append(Edge(from: service.name, to: dependency.name, kind: .dependency, label: "dépend de"))
                }
            }
            // Volumes montés.
            for value in service.mounts.values {
                if case .volume(let volume)? = Mount(value) {
                    if !nodes.contains(where: { $0.id == "volume:\(volume)" }) {
                        nodes.append(Node(id: "volume:\(volume)", kind: .volume, facet: nil))
                    }
                    edges.append(Edge(from: service.name, to: "volume:\(volume)", kind: .volume, label: ""))
                }
            }
        }
        if edges.contains(where: { $0.from == "mac" }) {
            nodes.insert(Node(id: "mac", kind: .mac, facet: nil), at: 0)
        }

        // Colonnes : profondeur la plus longue vers les données (les données à droite).
        var depth: [String: Int] = [:]
        func measure(_ id: String, _ visiting: Set<String>) -> Int {
            if let known = depth[id] { return known }
            guard !visiting.contains(id) else { return 0 }
            let targets = edges.filter { $0.from == id }.map(\.to)
            let value = targets.isEmpty ? 0 : 1 + (targets.map { measure($0, visiting.union([id])) }.max() ?? 0)
            depth[id] = value
            return value
        }
        nodes.forEach { _ = measure($0.id, []) }
        let deepest = depth.values.max() ?? 0
        for index in nodes.indices { nodes[index].column = deepest - (depth[nodes[index].id] ?? 0) }

        // Placement : colonnes espacées, cartes centrées verticalement dans leur colonne.
        let columns = Dictionary(grouping: nodes.indices, by: { nodes[$0].column })
        let tallest = columns.values.map { $0.reduce(0) { $0 + nodes[$1].size.height + 44 } }.max() ?? 0
        for (column, members) in columns {
            let ordered = members.sorted { nodes[$0].id < nodes[$1].id }
            let height = ordered.reduce(0) { $0 + nodes[$1].size.height + 44 } - 44
            var y = 60 + (tallest - height) / 2
            for index in ordered {
                let size = nodes[index].size
                nodes[index].position = CGPoint(x: 60 + CGFloat(column) * 300 + size.width / 2, y: y + size.height / 2)
                y += size.height + 44
            }
        }
        self.nodes = nodes
        self.edges = edges
        self.size = CGSize(width: 120 + CGFloat(deepest + 1) * 300, height: max(tallest + 120, 400))
    }

    func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// Ports joignables depuis le Mac. Seule une publication sur toutes les interfaces de la VM
    /// (`8080:80`, `0.0.0.0:8080:80`, `[::]:8080:80`…) est relayée sur `localhost` ; une adresse
    /// précise (`127.0.0.1:8080:80`) reste interne à la VM. En cas de doute, le port est montré :
    /// mieux vaut signaler un port peut-être exposé que le cacher.
    static func publishedPorts(_ spec: [String: JSONValue]) -> [String] {
        (spec["ports"]?.arrayValue ?? []).compactMap { value -> String? in
            let text = (value.stringValue ?? value.description).trimmingCharacters(in: .whitespaces)
            let body = String(text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            var address: String?
            var rest = body
            if body.hasPrefix("["), let close = body.firstIndex(of: "]") {
                address = String(body[body.index(after: body.startIndex)..<close])
                rest = String(body[body.index(after: close)...].drop { $0 == ":" })
            }
            let parts = rest.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if address == nil, parts.count >= 3 { address = parts[0] }
            let numbers = address == nil ? parts : (parts.count >= 3 && body.first != "[" ? Array(parts.dropFirst()) : parts)
            // Port de l'hôte : l'avant-dernier élément ; seul, le port du conteneur est publié sur un port libre.
            let hostPort = numbers.count >= 2 ? numbers[numbers.count - 2] : "libre"
            guard let address else { return hostPort.isEmpty ? "libre" : hostPort }
            return isWildcard(address) || !isAddress(address) ? (hostPort.isEmpty ? "libre" : hostPort) : nil
        }
    }

    /// Adresse « toutes interfaces » : vide, `*`, ou adresse IPv4/IPv6 entièrement nulle (`::`, `::0`,
    /// `0:0:0:0:0:0:0:0`, `::ffff:0.0.0.0`…).
    static func isWildcard(_ address: String) -> Bool {
        if address.isEmpty || address == "*" { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return v4.s_addr == 0 }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            return bytes.allSatisfy { $0 == 0 } || (bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF && bytes[12...].allSatisfy { $0 == 0 })
        }
        return false
    }

    /// L'élément est-il une adresse IP lisible ? Sinon (syntaxe inconnue), on ne cache pas le port.
    static func isAddress(_ text: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }

    /// Hôtes cités dans une valeur : `scheme://[user[:pass]@]hôte[:port]` ou `hôte:port`.
    static func hosts(in text: String) -> [(String, String?)] {
        var results: [(String, String?)] = []
        let pattern = #"(?:[a-z][a-z0-9+.-]*://)?(?:[^@/\s]+@)?([a-z0-9][a-z0-9_-]*)(?::([0-9]{2,5}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let host = Range(match.range(at: 1), in: text).map({ String(text[$0]) }) else { continue }
            let port = Range(match.range(at: 2), in: text).map { String(text[$0]) }
            results.append((host.lowercased(), port))
        }
        return results
    }
}

// MARK: - Vue

/// Onglet « Schéma » d'un projet : la configuration de la branche consultée, en carte de services.
struct GraphView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @State private var selected: String?

    var body: some View {
        if let flap = table.selectedFlap, let sheet = table.selectedSheet,
           let head = table.rows.first(where: { $0.crease.id == flap.headCreaseID })?.crease,
           let pattern = table.pattern(of: head) {
            let map = ConnectionMap(pattern: pattern)
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    canvas(map, sheet: sheet)
                    if let id = selected ?? map.nodes.first(where: { $0.kind == .service })?.id,
                       let node = map.node(id), node.kind == .service, proxy.size.width >= 700 {
                        Divider()
                        ServicePanel(node: node, map: map, container: container(for: node, sheet: sheet))
                            .frame(width: 300)
                            .background(Kami.sheet)
                    }
                }
            }
        } else {
            EmptyState(title: "Rien à schématiser", message: "Choisissez une branche dans la barre latérale.")
        }
    }

    private func canvas(_ map: ConnectionMap, sheet: Sheet) -> some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in map.edges {
                        guard let from = map.node(edge.from), let to = map.node(edge.to) else { continue }
                        let start = CGPoint(x: from.position.x + from.size.width / 2, y: from.position.y)
                        let end = CGPoint(x: to.position.x - to.size.width / 2, y: to.position.y)
                        var path = Path()
                        path.move(to: start)
                        let middle = (start.x + end.x) / 2
                        path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
                        context.stroke(path, with: .color(color(edge.kind)), style: StrokeStyle(lineWidth: 1.6, dash: dash(edge.kind)))
                    }
                }
                .frame(width: map.size.width, height: map.size.height)
                ForEach(map.edges.filter { !$0.label.isEmpty && $0.kind != .dependency }) { edge in
                    if let from = map.node(edge.from), let to = map.node(edge.to) {
                        Text(edge.label)
                            .font(Kami.mono(10.5))
                            .foregroundStyle(color(edge.kind))
                            .padding(.horizontal, 4)
                            .background(Kami.board)
                            .position(x: (from.position.x + from.size.width / 2 + to.position.x - to.size.width / 2) / 2,
                                      y: (from.position.y + to.position.y) / 2 - 9)
                    }
                }
                ForEach(map.nodes) { node in
                    NodeCard(node: node, map: map, isSelected: node.id == selected, container: container(for: node, sheet: sheet))
                        .frame(width: node.size.width, height: node.size.height)
                        .position(node.position)
                        .onTapGesture { if node.kind == .service { selected = node.id } }
                }
            }
            .frame(width: map.size.width, height: map.size.height, alignment: .topLeading)
        }
        .background { DotGrid() }
        .safeAreaInset(edge: .top, spacing: 0) {
            // État de la branche et services partagés avec les autres branches en marche.
            PressStrip().padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { legend }
    }

    private var legend: some View {
        HStack(spacing: 18) {
            legendItem("trafic depuis le Mac", .http)
            legendItem("connexion déduite des variables", .environment)
            legendItem("pli vallée : dépend de", .dependency)
            legendItem("volume", .volume)
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(Kami.inkFaint)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Kami.board.opacity(0.92))
    }

    private func legendItem(_ label: String, _ kind: ConnectionMap.EdgeKind) -> some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 0, y: 2)); $0.addLine(to: CGPoint(x: 22, y: 2)) }
                .stroke(color(kind), style: StrokeStyle(lineWidth: 1.6, dash: dash(kind)))
                .frame(width: 22, height: 4)
            Text(label)
        }
    }

    private func color(_ kind: ConnectionMap.EdgeKind) -> Color {
        switch kind {
        case .http: Kami.kin
        case .environment: Kami.paper(0).face
        case .dependency: Kami.inkFaint
        case .volume: Kami.paper(3).face
        }
    }

    private func dash(_ kind: ConnectionMap.EdgeKind) -> [CGFloat] {
        switch kind {
        case .http, .environment: []
        case .dependency: [5, 3.5]
        case .volume: [2, 3]
        }
    }

    /// Conteneur en marche pour ce service (sur n'importe quelle branche du projet), s'il y en a un.
    private func container(for node: ConnectionMap.Node, sheet: Sheet) -> Container? {
        guard let facet = node.facet else { return nil }
        return desk.containers.first {
            $0.labels["dev.origami.sheet"] == sheet.id.uuidString && $0.labels["dev.origami.facet"] == facet.id.uuidString
        }
    }
}

/// Fond en grille de points, comme une table de travail.
private struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 22
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.4, height: 1.4)), with: .color(Kami.ink.opacity(0.08)))
                    x += step
                }
                y += step
            }
        }
        .background(Kami.board)
        .accessibilityHidden(true)
    }
}

private struct NodeCard: View {
    let node: ConnectionMap.Node
    let map: ConnectionMap
    let isSelected: Bool
    let container: Container?

    var body: some View {
        switch node.kind {
        case .mac:
            VStack(alignment: .leading, spacing: 4) {
                Text("Mac").font(.system(size: 12, weight: .bold)).foregroundStyle(Kami.kin)
                ForEach(map.edges.filter { $0.from == "mac" }) { edge in
                    Text("localhost\(edge.label)").font(Kami.mono(11)).foregroundStyle(Kami.inkSoft)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Kami.kin.opacity(0.45)))
        case .volume:
            HStack(spacing: 6) {
                Image(systemName: "externaldrive").font(.system(size: 11))
                Text(String(node.id.dropFirst("volume:".count))).font(Kami.mono(11))
            }
            .foregroundStyle(Kami.inkSoft)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Kami.board, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Kami.crease, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        case .service:
            let spec = node.facet?.spec.objectValue ?? [:]
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Kami.paper(0).face).frame(height: 3)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Circle().fill(container?.isRunning == true ? Kami.paper(1).face : Kami.inkFaint).frame(width: 7, height: 7)
                        Text(node.id).font(.system(size: 14, weight: .bold))
                        Spacer()
                        if let port = ConnectionMap.publishedPorts(spec).first {
                            Text(":\(port)").font(Kami.mono(11)).foregroundStyle(Kami.kin)
                        }
                    }
                    Text(spec["image"]?.stringValue ?? "image à construire")
                        .font(Kami.mono(11))
                        .foregroundStyle(Kami.inkFaint)
                        .lineLimit(1)
                    Text(container.map { $0.isRunning ? "en marche" : $0.status } ?? "arrêté")
                        .font(.system(size: 11))
                        .foregroundStyle(Kami.inkFaint)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Kami.kin : Kami.crease, lineWidth: isSelected ? 1.5 : 1))
            .shadow(color: isSelected ? Kami.kin.opacity(0.2) : .black.opacity(0.25), radius: isSelected ? 8 : 10, y: 4)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

/// Panneau du service sélectionné : connexions, variables (secrets masqués), état.
private struct ServicePanel: View {
    let node: ConnectionMap.Node
    let map: ConnectionMap
    let container: Container?

    var body: some View {
        let spec = node.facet?.spec.objectValue ?? [:]
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(node.id).font(Kami.mincho(22, bold: true))
                    if let container {
                        Text(container.isRunning ? "en marche" : "arrêté")
                            .font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .foregroundStyle(container.isRunning ? Kami.paper(1).face : Kami.inkFaint)
                            .background((container.isRunning ? Kami.paper(1).face : Kami.inkFaint).opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(spec["image"]?.stringValue ?? "image à construire").font(Kami.mono(12)).foregroundStyle(Kami.inkSoft)
                section("Connexions") {
                    ForEach(map.edges.filter { $0.from == node.id || $0.to == node.id }) { edge in
                        HStack {
                            Text(edge.from == node.id ? "→ \(display(edge.to))" : "← \(display(edge.from))")
                            Spacer()
                            Text(edge.label).font(Kami.mono(11)).foregroundStyle(Kami.inkFaint).lineLimit(1)
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Kami.board, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                if let env = spec["env"]?.objectValue, !env.isEmpty {
                    section("Variables") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(env.keys.sorted(), id: \.self) { key in
                                let value = env[key]?.stringValue ?? env[key]?.description ?? ""
                                (Text("\(key)=").foregroundStyle(Kami.inkSoft)
                                 + Text(value).foregroundStyle(value.contains("secret:") ? Kami.kin : Kami.ink))
                                    .font(Kami.mono(11.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Kami.board, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(22)
        }
    }

    private func display(_ id: String) -> String {
        id == "mac" ? "Mac" : id.replacingOccurrences(of: "volume:", with: "volume ")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
            content()
        }
    }
}
