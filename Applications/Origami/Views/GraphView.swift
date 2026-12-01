import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiPress
import SwiftUI

/// Onglet « Schéma » d'un projet, à la manière de Railway : la configuration de la branche
/// consultée en carte de services (`FoldMap` du noyau), de gauche à droite des points d'entrée
/// vers les données, regroupés par dépôt GitHub d'origine.
struct GraphView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @State private var selected: String?

    /// Marge autour de la grille du noyau.
    static let inset = CGPoint(x: 40, y: 56)

    var body: some View {
        if let flap = table.selectedFlap, let sheet = table.selectedSheet,
           let head = table.rows.first(where: { $0.crease.id == flap.headCreaseID })?.crease,
           let pattern = table.pattern(of: head) {
            let full = FoldMap.make(pattern, revisions: revisions(sheet))
            let map = Self.compact(Self.withoutSecrets(full))
            let current = selected ?? map.nodes.first(where: { $0.kind == .service })?.id
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    canvas(map, pattern: pattern, sheet: sheet, current: current)
                    if proxy.size.width >= 700, let node = map.nodes.first(where: { $0.id == current }),
                       node.kind == .service || node.kind == .datastore {
                        Divider()
                        ServicePanel(node: node, map: map, flap: flap, container: container(node.name, pattern: pattern, sheet: sheet),
                                     secrets: Self.secrets(of: node, in: full), project: sheet.name)
                            .id("\(node.id)-\(flap.headCreaseID)")
                            .frame(width: 310)
                            .background(Kami.sheet)
                    }
                }
            }
        } else {
            EmptyState(title: "Rien à schématiser", message: "Choisissez une branche dans la barre latérale.")
        }
    }

    // MARK: Carte

    private func canvas(_ map: FoldMap, pattern: CreasePattern, sheet: Sheet, current: String?) -> some View {
        let size = CGSize(width: map.width + FoldMap.columnWidth + Self.inset.x * 2, height: map.height + FoldMap.rowHeight + Self.inset.y * 2)
        let groups = repositoryGroups(map, sheet: sheet)
        // La carte s'ajuste à la largeur disponible (jamais agrandie) : tout le schéma d'un coup d'œil.
        return GeometryReader { proxy in
            // Lisible avant tout : au-dessous de 75 %, on fait défiler plutôt que de rétrécir encore.
            let scale = min(1, max(0.75, (proxy.size.width - 16) / size.width))
            ScrollView([.horizontal, .vertical]) {
                mapContent(map, pattern: pattern, sheet: sheet, current: current, size: size, groups: groups)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .topLeading)
            }
        }
        .background { DotGrid() }
        .safeAreaInset(edge: .top, spacing: 0) { PressStrip().padding(.bottom, 10) }
        .safeAreaInset(edge: .bottom, spacing: 0) { legend }
    }

    private func mapContent(_ map: FoldMap, pattern: CreasePattern, sheet: Sheet, current: String?, size: CGSize,
                            groups: [RepositoryFrame.Group]) -> some View {
        Group {
            ZStack(alignment: .topLeading) {
                // Cadres des dépôts, derrière tout le reste.
                ForEach(groups, id: \.name) { group in
                    RepositoryFrame(group: group)
                }
                // Grand projet : les liens du service sélectionné ressortent, les autres restent en
                // filigrane ; les traits du Mac vers chaque port ne sont tirés que pour la sélection.
                let crowded = map.edges.count > 14
                Canvas { context, _ in
                    for edge in map.edges {
                        let touches = edge.from == current || edge.to == current
                        if crowded, edge.kind == .http, !touches { continue }
                        guard let from = map.nodes.first(where: { $0.id == edge.from }),
                              let to = map.nodes.first(where: { $0.id == edge.to }) else { continue }
                        let start = anchor(from, right: true), end = anchor(to, right: false)
                        var path = Path()
                        path.move(to: start)
                        let middle = (start.x + end.x) / 2
                        path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
                        context.stroke(path, with: .color(Self.color(edge.kind).opacity(crowded && !touches ? 0.16 : 1)),
                                       style: StrokeStyle(lineWidth: touches && crowded ? 2 : 1.6, dash: Self.dash(edge.kind)))
                    }
                }
                .frame(width: size.width, height: size.height)
                ForEach(map.edges.filter { Self.label($0) != nil && (!crowded || $0.from == current || $0.to == current) }) { edge in
                    if let from = map.nodes.first(where: { $0.id == edge.from }), let to = map.nodes.first(where: { $0.id == edge.to }) {
                        let start = anchor(from, right: true), end = anchor(to, right: false)
                        Text(Self.label(edge) ?? "")
                            .font(Kami.mono(10.5))
                            .foregroundStyle(Self.color(edge.kind))
                            .padding(.horizontal, 4)
                            .background(Kami.board)
                            .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 9)
                    }
                }
                ForEach(map.nodes) { node in
                    MapCard(node: node, map: map, isSelected: node.id == current,
                            container: container(node.name, pattern: pattern, sheet: sheet))
                        .frame(width: Self.cardSize(node).width, height: Self.cardSize(node).height)
                        .position(center(node))
                        .onTapGesture { if node.kind == .service || node.kind == .datastore { selected = node.id } }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    /// Le schéma montre l'architecture, pas les secrets : ni leurs cartes, ni leurs liens.
    static func withoutSecrets(_ map: FoldMap) -> FoldMap {
        var map = map
        map.nodes.removeAll { $0.kind == .secret }
        map.edges.removeAll { $0.kind == .secret }
        return map
    }

    /// Secrets utilisés par un service, et les autres services qui partagent chacun d'eux.
    static func secrets(of node: FoldMap.Node, in map: FoldMap) -> [(name: String, sharedWith: [String])] {
        let mine = Set(map.edges.filter { $0.kind == .secret && $0.from == node.id }.map(\.to))
        return mine.sorted().map { id in
            let users = map.edges.filter { $0.kind == .secret && $0.to == id && $0.from != node.id }
                .compactMap { edge in map.nodes.first { $0.id == edge.from }?.name }
            let name = map.nodes.first { $0.id == id }?.name ?? String(id.split(separator: "/").last ?? "")
            return (name, Array(Set(users)).sorted())
        }
    }

    /// Disposition des grands projets : une colonne de plus de `rows` cartes est répartie en
    /// sous-colonnes, pour que le schéma reste dans l'écran plutôt que de s'étirer en hauteur.
    static func compact(_ map: FoldMap, rows: Int = 7) -> FoldMap {
        var map = map
        let columns = Dictionary(grouping: map.nodes.indices, by: { map.nodes[$0].column }).sorted { $0.key < $1.key }
        var next = 0
        var tallest = 0
        for (_, members) in columns {
            let ordered = members.sorted { map.nodes[$0].row < map.nodes[$1].row }
            let chunks = stride(from: 0, to: ordered.count, by: rows).map { Array(ordered[$0..<min($0 + rows, ordered.count)]) }
            for chunk in chunks {
                for (row, index) in chunk.enumerated() {
                    map.nodes[index].x = Double(next) * FoldMap.columnWidth
                    map.nodes[index].y = Double(row) * FoldMap.rowHeight
                }
                tallest = max(tallest, chunk.count)
                next += 1
            }
        }
        map.width = Double(max(next - 1, 0)) * FoldMap.columnWidth
        map.height = Double(max(tallest - 1, 0)) * FoldMap.rowHeight
        return map
    }

    static func cardSize(_ node: FoldMap.Node) -> CGSize {
        switch node.kind {
        case .service, .datastore: CGSize(width: 220, height: 84)
        case .mac: CGSize(width: 170, height: 74)
        case .volume, .secret: CGSize(width: 180, height: 38)
        }
    }

    private func center(_ node: FoldMap.Node) -> CGPoint {
        let size = Self.cardSize(node)
        return CGPoint(x: Self.inset.x + node.x + size.width / 2, y: Self.inset.y + node.y + size.height / 2)
    }

    private func anchor(_ node: FoldMap.Node, right: Bool) -> CGPoint {
        let c = center(node)
        return CGPoint(x: c.x + (right ? 1 : -1) * Self.cardSize(node).width / 2, y: c.y)
    }

    /// Cadres par dépôt : la boîte qui englobe les services construits depuis chaque dépôt.
    private func repositoryGroups(_ map: FoldMap, sheet: Sheet) -> [RepositoryFrame.Group] {
        let reams = table.reams(of: sheet)
        let built = map.nodes.filter { $0.build != nil }
        let byRepository = Dictionary(grouping: built) { $0.build?.repository ?? reams.first?.name ?? "" }
        // Au-delà de quelques dépôts, les cadres se chevaucheraient : chaque carte porte déjà son dépôt.
        guard byRepository.count <= 6 else { return [] }
        return byRepository.keys.sorted().enumerated().compactMap { index, name in
            // Un dépôt d'un seul service n'a pas de cadre : son nom figure déjà dans la carte.
            guard !name.isEmpty, let members = byRepository[name], members.count >= 2 else { return nil }
            let rects = members.map { node -> CGRect in
                let size = Self.cardSize(node)
                let c = center(node)
                return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            }
            let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }.insetBy(dx: -16, dy: -22)
            let ream = reams.first { $0.name == name }
            let ref = members.compactMap { $0.build?.ref }.first ?? ream?.branch
            return RepositoryFrame.Group(name: name, remote: ream?.remote, ref: ref, frame: bounds, paper: Kami.paper(index))
        }
    }

    private var legend: some View {
        ScrollView(.horizontal) {
        HStack(spacing: 18) {
            legendItem("trafic depuis le Mac", .http)
            legendItem("connexion déduite de l'environnement", .network)
            legendItem("pli vallée : dépend de", .dependsOn)
            legendItem("volume", .volume)
        }
        .fixedSize()
        }
        .scrollIndicators(.never)
        .font(.system(size: 11))
        .foregroundStyle(Kami.inkFaint)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Kami.board.opacity(0.92))
    }

    private func legendItem(_ label: String, _ kind: FoldMap.Edge.Kind) -> some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 0, y: 2)); $0.addLine(to: CGPoint(x: 22, y: 2)) }
                .stroke(Self.color(kind), style: StrokeStyle(lineWidth: 1.6, dash: Self.dash(kind)))
                .frame(width: 22, height: 4)
            Text(label)
        }
    }

    static func color(_ kind: FoldMap.Edge.Kind) -> Color {
        switch kind {
        case .http: Kami.kin
        case .network: Kami.paper(0).face
        case .dependsOn: Kami.inkFaint
        case .volume: Kami.paper(3).face
        case .secret: Kami.paper(2).face
        }
    }

    static func dash(_ kind: FoldMap.Edge.Kind) -> [CGFloat] {
        switch kind {
        case .http, .network: []
        case .dependsOn: [5, 3.5]
        case .volume: [2, 3]
        case .secret: [7, 2.5, 1.5, 2.5]
        }
    }

    static func kindName(_ kind: FoldMap.Edge.Kind) -> String {
        switch kind {
        case .http: "HTTP"
        case .network: "réseau"
        case .dependsOn: "dépend de"
        case .volume: "volume"
        case .secret: "secret"
        }
    }

    static func label(_ edge: FoldMap.Edge) -> String? {
        switch edge.kind {
        case .http:
            return edge.port.map { ":\($0)" }
        case .network:
            let text = [edge.variable, edge.port.map { ":\($0)" }].compactMap { $0 }.joined(separator: " ")
            return text.isEmpty ? nil : text
        case .dependsOn, .volume, .secret:
            return nil
        }
    }

    /// Commit réellement construit, par service, d'après les conteneurs en marche du projet.
    private func revisions(_ sheet: Sheet) -> [String: String] {
        guard let flap = table.selectedFlap,
              let head = table.rows.first(where: { $0.crease.id == flap.headCreaseID })?.crease,
              let pattern = table.pattern(of: head) else { return [:] }
        var result: [String: String] = [:]
        for facet in pattern.facets where facet.kind == .container {
            if let sha = container(facet.name, pattern: pattern, sheet: sheet)?.labels[PressPlan.sourceSHALabel] {
                result[facet.name] = sha
            }
        }
        return result
    }

    private func container(_ service: String, pattern: CreasePattern, sheet: Sheet) -> Container? {
        guard let facet = pattern.facets.first(where: { $0.kind == .container && $0.name == service }) else { return nil }
        return desk.containers.first {
            $0.labels["dev.origami.sheet"] == sheet.id.uuidString && $0.labels[PressPlan.facetLabel] == facet.id.uuidString
        }
    }
}

/// Cadre d'un dépôt GitHub autour de ses services.
private struct RepositoryFrame: View {
    struct Group {
        let name: String
        let remote: String?
        let ref: String?
        let frame: CGRect
        let paper: Kami.Paper
    }

    let group: Group

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(group.paper.face.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .frame(width: group.frame.width, height: group.frame.height)
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 9, weight: .bold))
                Text(display).font(.system(size: 11.5))
            }
            .foregroundStyle(group.paper.face)
            .padding(.horizontal, 8)
            .background(Kami.board)
            .offset(x: 14, y: -8)
        }
        .offset(x: group.frame.minX, y: group.frame.minY)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dépôt \(display)")
    }

    private var display: String {
        let name = group.remote.map { remote in
            Ream.redactedRemote(remote).replacingOccurrences(of: "https://github.com/", with: "").replacingOccurrences(of: ".git", with: "")
        } ?? group.name
        return group.ref.map { "\(name) · \($0)" } ?? name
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

/// Une carte de la carte de pliage.
private struct MapCard: View {
    let node: FoldMap.Node
    let map: FoldMap
    let isSelected: Bool
    let container: Container?

    var body: some View {
        switch node.kind {
        case .mac:
            VStack(alignment: .leading, spacing: 4) {
                let published = map.edges.filter { $0.from == node.id && $0.kind == .http }
                Text("Mac").font(.system(size: 12, weight: .bold)).foregroundStyle(Kami.kin)
                ForEach(published.prefix(published.count > 3 ? 2 : 3)) { edge in
                    Text(verbatim: "localhost:\(edge.port.map(String.init) ?? "?")").font(Kami.mono(11)).foregroundStyle(Kami.inkSoft)
                }
                if published.count > 3 {
                    Text("et \(published.count - 2) autres ports").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Kami.kin.opacity(0.45)))
        case .volume, .secret:
            HStack(spacing: 6) {
                Image(systemName: node.kind == .volume ? "externaldrive" : "key").font(.system(size: 11))
                Text(node.name).font(Kami.mono(11)).lineLimit(1)
            }
            .foregroundStyle(node.kind == .secret ? Kami.paper(2).face : Kami.inkSoft)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Kami.board, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Kami.crease, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        case .service, .datastore:
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(node.kind == .datastore ? Kami.paper(3).face : Kami.paper(0).face).frame(height: 3)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Circle().fill(container?.isRunning == true ? Kami.paper(1).face : Kami.inkFaint).frame(width: 7, height: 7)
                        if node.kind == .datastore { Image(systemName: "cylinder").font(.system(size: 11)).foregroundStyle(Kami.inkSoft) }
                        Text(node.name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                        Spacer()
                        if let port = node.ports.first(where: \.relayed)?.host {
                            Text(verbatim: ":\(port)").font(Kami.mono(11)).foregroundStyle(Kami.kin)
                        } else if !node.ports.isEmpty {
                            Text("interne").font(.system(size: 10.5)).foregroundStyle(Kami.inkFaint)
                        }
                    }
                    Text(subtitle).font(Kami.mono(11)).foregroundStyle(Kami.inkFaint).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.system(size: 11)).foregroundStyle(Kami.inkFaint).lineLimit(1)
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

    private var subtitle: String {
        if let build = node.build {
            // Dépôt d'origine (et dossier dans un monorepo), puis la référence construite.
            let path = build.context == "." ? "" : "/\(build.context)"
            return "\(build.repository ?? "build")\(path)" + (build.ref.map { " @\($0)" } ?? "")
        }
        return node.image ?? ""
    }

    private var detail: String {
        var parts: [String] = [container.map { $0.isRunning ? "en marche" : $0.status } ?? "arrêté"]
        if let sha = node.build?.sha { parts.append(String(sha.prefix(7))) }
        if let memory = node.resources?.memory { parts.append(memory) }
        if let cpu = node.resources?.cpu { parts.append("\(cpu) CPU") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Panneau du service

/// Le service sélectionné : source Git et ressources (modifiables), ports, connexions.
private struct ServicePanel: View {
    @Environment(FoldingTable.self) private var table
    let node: FoldMap.Node
    let map: FoldMap
    let flap: Flap
    let container: Container?
    /// Secrets de ce service : on ne les saisit qu'ici, service par service.
    var secrets: [(name: String, sharedWith: [String])] = []
    var project = ""

    @State private var ref = ""
    @State private var memory = ""
    @State private var cpu = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Text(node.name).font(Kami.mincho(22, bold: true))
                    if let container {
                        Text(container.isRunning ? "en marche" : "arrêté")
                            .font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .foregroundStyle(container.isRunning ? Kami.paper(1).face : Kami.inkFaint)
                            .background((container.isRunning ? Kami.paper(1).face : Kami.inkFaint).opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    }
                }

                if let build = node.build {
                    section("Source Git") {
                        Text([build.repository, "\(build.context)/\(build.dockerfile)"].compactMap { $0 }.joined(separator: " · "))
                            .font(Kami.mono(11.5)).foregroundStyle(Kami.inkSoft)
                        if let sha = build.sha {
                            Text("construit depuis \(String(sha.prefix(10)))").font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
                        }
                        HStack(spacing: 8) {
                            TextField("", text: $ref, prompt: Text("branche, tag ou commit"))
                                .textFieldStyle(PaperFieldStyle())
                            Button("Déployer") { deployRef() }
                                .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                                .disabled(ref == (build.ref ?? ""))
                                .help("Enregistre une version de « \(flap.name) » où ce seul service est construit depuis cette référence")
                        }
                        Text("Vide : le dossier de travail du dépôt.").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                    }
                } else if let image = node.image {
                    section("Image") { Text(image).font(Kami.mono(12)).foregroundStyle(Kami.inkSoft) }
                }

                section("Ressources") {
                    HStack(spacing: 8) {
                        TextField("", text: $memory, prompt: Text("mémoire, ex. 512Mi"))
                            .textFieldStyle(PaperFieldStyle())
                        TextField("", text: $cpu, prompt: Text("CPU, ex. 0.5"))
                            .textFieldStyle(PaperFieldStyle())
                            .frame(width: 100)
                    }
                    HStack {
                        Text("Vide : pas de limite.").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                        Spacer()
                        Button("Appliquer") { applyResources() }
                            .buttonStyle(PaperButtonStyle())
                            .disabled(memory == (node.resources?.memory ?? "") && cpu == (node.resources?.cpu ?? ""))
                    }
                }

                if !secrets.isEmpty {
                    section("Secrets") {
                        ForEach(secrets, id: \.name) { secret in
                            SecretField(name: secret.name, sharedWith: secret.sharedWith, project: project)
                        }
                        Text("Rangés dans le trousseau de macOS, jamais affichés ni versionnés.")
                            .font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                    }
                }

                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(Kami.removed).fixedSize(horizontal: false, vertical: true)
                }

                if !node.ports.isEmpty || !node.invalidPorts.isEmpty {
                    section("Ports") {
                        ForEach(Array(node.ports.enumerated()), id: \.offset) { _, port in
                            HStack {
                                Text(verbatim: "\(port.host.map(String.init) ?? "libre") → \(String(port.container))/\(port.proto)").font(Kami.mono(11.5))
                                Spacer()
                                if let url = port.url, let link = URL(string: url) {
                                    Link(url.replacingOccurrences(of: "http://", with: ""), destination: link).font(Kami.mono(11)).foregroundStyle(Kami.kin)
                                } else {
                                    Text("interne à la VM").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                                }
                            }
                        }
                        ForEach(node.invalidPorts, id: \.self) { text in
                            Text("illisible : \(text)").font(Kami.mono(11)).foregroundStyle(Kami.removed)
                        }
                    }
                }

                section("Connexions") {
                    ForEach(map.edges.filter { ($0.from == node.id || $0.to == node.id) && $0.from != $0.to && $0.kind != .secret }) { edge in
                        HStack {
                            Text(edge.from == node.id ? "→ \(name(edge.to))" : "← \(name(edge.from))")
                            Spacer()
                            Text(GraphView.label(edge) ?? GraphView.kindName(edge.kind)).font(Kami.mono(11)).foregroundStyle(GraphView.color(edge.kind)).lineLimit(1)
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Kami.board, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(22)
        }
        .onAppear {
            ref = node.build?.ref ?? ""
            memory = node.resources?.memory ?? ""
            cpu = node.resources?.cpu ?? ""
        }
    }

    private func name(_ id: String) -> String {
        map.nodes.first { $0.id == id }.map { $0.kind == .mac ? "Mac" : $0.name } ?? id
    }

    private func deployRef() {
        let value = ref.trimmingCharacters(in: .whitespaces)
        if !value.isEmpty, !Ream.isValidRef(value) { error = "Référence Git invalide : \(value)"; return }
        let message = value.isEmpty ? "\(node.name) : construit depuis le dossier de travail" : "\(node.name) : construit depuis \(value)"
        error = table.updateService(node.name, on: flap, message: message) { spec in
            guard var recipe = try BuildRecipe(spec: .object(spec)) else { return }
            recipe.ref = value.isEmpty ? nil : value
            spec["build"] = recipe.jsonValue
        }
    }

    private func applyResources() {
        let memory = memory.trimmingCharacters(in: .whitespaces), cpu = cpu.trimmingCharacters(in: .whitespaces)
        let message = "\(node.name) : ressources \(memory.isEmpty ? "mémoire libre" : memory), \(cpu.isEmpty ? "CPU libre" : cpu + " CPU")"
        error = table.updateService(node.name, on: flap, message: message) { spec in
            var resources: [String: JSONValue] = [:]
            if !memory.isEmpty { resources["memory"] = .string(memory) }
            if !cpu.isEmpty { resources["cpu"] = .string(cpu) }
            spec["resources"] = resources.isEmpty ? nil : .object(resources)
            // Validation stricte des unités, avec un message lisible.
            _ = try ResourceLimits(spec: .object(spec))
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
            content()
        }
    }
}

/// Saisie d'un secret pour un service : la valeur n'est jamais relue à l'écran, seul son état l'est.
private struct SecretField: View {
    let name: String
    let sharedWith: [String]
    let project: String
    @State private var value = ""
    @State private var isSet = false
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(isSet ? Kami.paper(1).face : Kami.kin).frame(width: 6, height: 6)
                Text(name).font(Kami.mono(11.5))
                Spacer()
                Text(isSet ? (saved ? "enregistré" : "renseigné") : "à renseigner")
                    .font(.system(size: 11))
                    .foregroundStyle(isSet ? Kami.inkFaint : Kami.kin)
            }
            HStack(spacing: 8) {
                SecureField("", text: $value, prompt: Text(isSet ? "remplacer la valeur" : "valeur"))
                    .textFieldStyle(PaperFieldStyle())
                    .onSubmit(save)
                Button("Enregistrer", action: save)
                    .buttonStyle(PaperButtonStyle())
                    .disabled(value.isEmpty)
            }
            if !sharedWith.isEmpty {
                Text("Partagé avec \(sharedWith.joined(separator: ", "))")
                    .font(.system(size: 10.5)).foregroundStyle(Kami.inkFaint).lineLimit(2)
            }
        }
        .padding(10)
        .background(Kami.board, in: RoundedRectangle(cornerRadius: 6))
        .onAppear(perform: refresh)
    }

    private var scope: String { PressPlan.dns(project) }

    private func refresh() {
        isSet = ((try? KeychainSecretStore().value(project: scope, name: name)) ?? nil) != nil
    }

    private func save() {
        guard !value.isEmpty else { return }
        try? KeychainSecretStore().store(value, project: scope, name: name)
        value = ""
        refresh()
        saved = isSet
    }
}
