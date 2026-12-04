import OrigamiBranching
import OrigamiCore
import OrigamiDomain
import OrigamiEngine
import OrigamiGit
import OrigamiPress
import SwiftUI

/// Onglet « Schéma » d'un projet, à la manière de Railway : la configuration de la branche
/// consultée en carte de services (`FoldMap` du noyau), de gauche à droite des points d'entrée
/// vers les données, regroupés par dépôt GitHub d'origine.
struct GraphView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @State private var selected: String?
    /// Carte en cours de déplacement et son décalage (les liens la suivent en direct).
    @State private var dragging: String?
    @State private var dragOffset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Zoom choisi (nil : le schéma s'ajuste à la fenêtre) et zoom au début d'un pincement.
    @State private var zoom: CGFloat?
    @State private var pinchStart: CGFloat?
    /// Échelle d'ajustement, mémorisée pour partir d'elle au premier zoom.
    @State private var fitScale: CGFloat = 1

    static let zoomRange: ClosedRange<CGFloat> = 0.25...2.5
    /// Largeur du panneau du service, réglée en tirant son bord gauche (gardée d'une session à l'autre).
    @AppStorage("schema.panelWidth") private var panelWidth: Double = 310
    @State private var panelDragStart: Double?
    /// Appels en direct entre services (connexions réelles relevées dans la VM).
    @State private var traffic = TrafficWatch()
    /// Appels en direct (relevé toutes les 2 s, animation) : coûteux sur un grand projet, désactivable.
    @AppStorage(TrafficWatch.enabledKey) private var liveTraffic = true

    /// Marge autour de la grille du noyau.
    static let inset = CGPoint(x: 40, y: 56)

    var body: some View {
        if let flap = table.selectedFlap, let sheet = table.selectedSheet,
           let head = table.rows.first(where: { $0.crease.id == flap.headCreaseID })?.crease,
           let pattern = table.pattern(of: head) {
            // Forme du schéma : automatique (la moins encombrée de colonnes, étoile, cercle, constellation),
            // ou choisie pour le projet. Grand projet en automatique : plan par familles.
            // Le calcul (graphe, quatre formes, forces) est gardé par commit, forme et révisions :
            // sélectionner un service ne le refait pas.
            let shape = table.arrangement(of: sheet)
            let drawn = Drawing.memo.drawing(head: head.id, shape: shape, revisions: revisions(sheet)) { revisions in
                let full = FoldMap.make(pattern, revisions: revisions)
                let visible = Self.withoutSecrets(full)
                let board = shape == .automatic ? Self.board(visible) : nil
                let arranged = board.map { ($0.map, FoldMap.Arrangement.columns) } ?? visible.arranged(shape, columns: Self.compact(visible))
                return Drawing(full: full, visible: visible, board: board, map: arranged.0, chosen: arranged.1)
            }
            let full = drawn.full, visible = drawn.visible, board = drawn.board
            let arranged = (drawn.map, drawn.chosen)
            // Cartes placées à la main (gardées dans le catalogue, par projet), puis carte en cours de déplacement.
            let layout = table.layout(of: sheet).filter { $0.key != FoldingTable.arrangementKey }
            let map = Self.moving(Self.placed(arranged.0, layout: layout), node: dragging, by: dragOffset)
            let free = arranged.1 != .columns
            let current = selected ?? map.nodes.first(where: { $0.kind == .service })?.id
                ?? map.nodes.first(where: { $0.kind == .datastore })?.id
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    canvas(map, pattern: pattern, sheet: sheet, current: current, board: board, layout: layout,
                           shape: shape, chosen: arranged.1, free: free)
                        .task(id: "\(sheet.id)-\(head.id)-\(liveTraffic)") { await traffic.run(desk: desk, sheet: sheet, pattern: pattern) }
                        .overlay(alignment: .bottomLeading) {
                            Button { liveTraffic.toggle() } label: {
                                Label(liveTraffic ? "Appels en direct" : "Appels en direct coupés",
                                      systemImage: liveTraffic ? "dot.radiowaves.left.and.right" : "pause.circle")
                                    .font(Kami.font(11))
                            }
                            .buttonStyle(PaperButtonStyle())
                            .help("Relever et animer les appels entre services (toutes les 2 s). À couper si l'app ralentit sur un grand projet.")
                            .padding(10)
                        }
                    if proxy.size.width >= 700, let node = map.nodes.first(where: { $0.id == current }),
                       node.kind == .service || node.kind == .datastore {
                        panelHandle(maximum: proxy.size.width - 320)
                        ServicePanel(node: node, map: visible, flap: flap, container: container(node.name, pattern: pattern, sheet: sheet),
                                     secrets: Self.secrets(of: node, in: full), project: sheet.name)
                            .id("\(node.id)-\(flap.headCreaseID)")
                            .frame(width: min(panelWidth, max(260, proxy.size.width - 320)))
                            .background(Kami.sheet)
                    }
                }
            }
        } else {
            EmptyState(title: "Rien à schématiser", message: "Choisissez une branche dans la barre latérale.")
        }
    }

    // MARK: Carte

    private func canvas(_ map: FoldMap, pattern: CreasePattern, sheet: Sheet, current: String?, board: Board?,
                        layout: [String: LayoutPoint], shape: FoldMap.Arrangement, chosen: FoldMap.Arrangement, free: Bool) -> some View {
        let size = CGSize(width: map.width + FoldMap.columnWidth + Self.inset.x * 2, height: map.height + FoldMap.rowHeight + Self.inset.y * 2)
        let groups = board == nil && !free ? repositoryGroups(map, sheet: sheet) : []
        // Par défaut, tout le schéma d'un coup d'œil (jamais agrandi) ; ensuite zoom au pincement, aux
        // boutons ou au clavier, et navigation par défilement dans les deux sens.
        return GeometryReader { proxy in
            let fit = max(Self.zoomRange.lowerBound,
                          min(1, (proxy.size.width - 16) / size.width, (proxy.size.height - 16) / size.height))
            let scale = zoom ?? fit
            ScrollView([.horizontal, .vertical]) {
                mapContent(map, pattern: pattern, sheet: sheet, current: current, size: size, groups: groups, board: board,
                           layout: layout, free: free, traffic: traffic.activity)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .topLeading)
            }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? scale
                    pinchStart = start
                    zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, start * value.magnification))
                }
                .onEnded { _ in pinchStart = nil })
            .onAppear { fitScale = fit }
            .onChange(of: fit) { _, value in fitScale = value }
            .overlay(alignment: .bottomTrailing) { zoomControls(scale: scale).padding(12) }
        }
        .background { DotGrid() }
        .safeAreaInset(edge: .top, spacing: 0) { PressStrip().padding(.bottom, 10) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                legend
                Menu {
                    ForEach(FoldMap.Arrangement.allCases, id: \.self) { option in
                        Button {
                            table.setArrangement(option, in: sheet)
                        } label: {
                            if option == shape { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                        }
                    }
                } label: {
                    Text(shape == .automatic ? "Forme : automatique (\(chosen.title.lowercased()))" : "Forme : \(shape.title.lowercased())")
                        .font(.system(size: 11.5))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Colonnes pour un flux d'appels, étoile autour d'un service central, cercle, constellation pour un maillage dense. Automatique : la forme dont les liens se croisent le moins.")
                if !layout.isEmpty {
                    Button("Disposition automatique") {
                        for node in layout.keys { table.setLayout(nil, node: node, in: sheet) }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .help("Remettre toutes les cartes déplacées à la main à leur place automatique.")
                    .padding(.trailing, 16)
                }
            }
        }
    }

    /// Bord gauche du panneau : on le tire pour l'élargir ou le rétrécir (260 points au moins, et
    /// toujours de la place pour le schéma) ; double-clic : largeur d'origine.
    private func panelHandle(maximum: CGFloat) -> some View {
        Rectangle()
            .fill(Kami.board)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    // Déplacement mesuré dans la fenêtre : la poignée bouge avec le bord, mesuré par rapport
                    // à elle, il revenait à zéro au relâchement et le panneau reprenait sa largeur.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let start = panelDragStart ?? panelWidth
                            panelDragStart = start
                            panelWidth = min(Double(max(maximum, 260)), max(260, start - value.translation.width))
                        }
                        .onEnded { _ in panelDragStart = nil })
                    .onTapGesture(count: 2) { panelWidth = 310 }
                    .help("Tirer pour élargir le panneau ; double-clic pour revenir à sa largeur d'origine")
            }
    }

    /// Zoom : moins, pourcentage (retour à 100 %), plus, ajuster ; ⌘−, ⌘0, ⌘+.
    private func zoomControls(scale: CGFloat) -> some View {
        func step(_ factor: CGFloat) {
            zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, ((zoom ?? fitScale) * factor * 20).rounded() / 20))
        }
        return HStack(spacing: 2) {
            Button { step(1 / 1.25) } label: { Image(systemName: "minus") }
                .keyboardShortcut("-", modifiers: .command)
                .help("Dézoomer (⌘−)")
            Button { zoom = 1 } label: { Text("\(Int((scale * 100).rounded())) %").font(Kami.mono(11)).frame(minWidth: 44) }
                .keyboardShortcut("0", modifiers: .command)
                .help("Taille réelle (⌘0)")
            Button { step(1.25) } label: { Image(systemName: "plus") }
                .keyboardShortcut("=", modifiers: .command)
                .help("Zoomer (⌘+)")
            Divider().frame(height: 14)
            Button { zoom = nil } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Ajuster le schéma à la fenêtre")
                .disabled(zoom == nil)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Kami.sheet.opacity(0.92), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Kami.board, lineWidth: 1))
    }

    private func mapContent(_ map: FoldMap, pattern: CreasePattern, sheet: Sheet, current: String?, size: CGSize,
                            groups: [RepositoryFrame.Group], board: Board?, layout: [String: LayoutPoint], free: Bool,
                            traffic: [TrafficMeter.Link: TrafficMeter.Activity]) -> some View {
        Group {
            ZStack(alignment: .topLeading) {
                // Bandes des familles (plan des grands projets).
                ForEach(board?.lanes ?? [], id: \.title) { lane in
                    LaneFrame(lane: lane, inset: Self.inset)
                }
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
                        let path = edgePath(from, to, board: board, free: free)
                        let faded = board != nil ? 0.07 : 0.16
                        context.stroke(path, with: .color(Self.color(edge.kind).opacity(crowded && !touches ? faded : 1)),
                                       style: StrokeStyle(lineWidth: touches && crowded ? 2 : 1.6, dash: Self.dash(edge.kind)))
                    }
                }
                .frame(width: size.width, height: size.height)
                // Appels en direct : points qui circulent de l'appelant vers l'appelé, plus nombreux quand
                // le débit monte ; un appel réel absent de la configuration est tracé en pointillés.
                let live = liveTraffic ? traffic.filter { $0.value.bytesPerSecond > 0 || $0.value.opened > 0 } : [:]
                if !live.isEmpty {
                    // « Réduire les animations » : les points restent immobiles (le pointillé des appels non déclarés reste).
                    TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
                        Canvas { context, _ in
                            let time = timeline.date.timeIntervalSinceReferenceDate
                            for (link, activity) in live {
                                guard let from = map.nodes.first(where: { $0.id == link.from }),
                                      let to = map.nodes.first(where: { $0.id == link.to }) else { continue }
                                let path = edgePath(from, to, board: board, free: free)
                                let declared = map.edges.contains { ($0.from == link.from && $0.to == link.to) || ($0.from == link.to && $0.to == link.from) }
                                if !declared {
                                    context.stroke(path, with: .color(Kami.kin.opacity(0.55)), style: StrokeStyle(lineWidth: 1.4, dash: [3, 4]))
                                }
                                let count = min(5, max(1, Int(log10(max(activity.bytesPerSecond, 10))) - 1))
                                for index in 0..<count {
                                    let progress = (time * 0.5 + Double(index) / Double(count)).truncatingRemainder(dividingBy: 1)
                                    guard let point = path.trimmedPath(from: 0, to: max(progress, 0.001)).currentPoint else { continue }
                                    let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
                                    context.fill(Path(ellipseIn: dot.insetBy(dx: -3, dy: -3)), with: .color(Kami.kin.opacity(0.18)))
                                    context.fill(Path(ellipseIn: dot), with: .color(Kami.kin))
                                }
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                    // Débit des liaisons du service sélectionné.
                    ForEach(live.filter { $0.key.from == current || $0.key.to == current }.map(\.key), id: \.self) { link in
                        if let from = map.nodes.first(where: { $0.id == link.from }), let to = map.nodes.first(where: { $0.id == link.to }),
                           let activity = live[link] {
                            Text(Self.rate(activity))
                                .font(Kami.mono(10))
                                .foregroundStyle(Kami.kin)
                                .padding(.horizontal, 4)
                                .background(Kami.board)
                                .position(Self.middle(borders(from, to)).applying(CGAffineTransform(translationX: 0, y: 18)))
                        }
                    }
                }
                ForEach(map.edges.filter { Self.label($0) != nil && (!crowded || $0.from == current || $0.to == current) }) { edge in
                    if let from = map.nodes.first(where: { $0.id == edge.from }), let to = map.nodes.first(where: { $0.id == edge.to }) {
                        Text(Self.label(edge) ?? "")
                            .font(Kami.mono(10.5))
                            .foregroundStyle(Self.color(edge.kind))
                            .padding(.horizontal, 4)
                            .background(Kami.board)
                            .position(free ? Self.middle(borders(from, to)) : labelPoint(from, to, board: board))
                    }
                }
                ForEach(map.nodes) { node in
                    MapCard(node: node, map: map, isSelected: node.id == current,
                            container: container(node.name, pattern: pattern, sheet: sheet),
                            uses: board?.uses[node.id] ?? [], usedBy: board?.usedBy[node.id])
                        .frame(width: Self.cardSize(node).width, height: Self.cardSize(node).height)
                        .position(center(node))
                        .onTapGesture { if node.kind == .service || node.kind == .datastore { selected = node.id } }
                        // Glisser une carte la déplace ; sa place est gardée avec le projet.
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("carte"))
                            .onChanged { value in
                                dragging = node.id
                                dragOffset = value.translation
                            }
                            .onEnded { value in
                                let x = node.x - dragOffset.width + value.translation.width
                                let y = node.y - dragOffset.height + value.translation.height
                                table.setLayout(LayoutPoint(x: max(0, (x / 10).rounded() * 10), y: max(0, (y / 10).rounded() * 10)),
                                                node: node.id, in: sheet)
                                dragging = nil
                                dragOffset = .zero
                            })
                        .contextMenu {
                            if layout[node.id] != nil {
                                Button("Remettre à sa place automatique") { table.setLayout(nil, node: node.id, in: sheet) }
                            }
                        }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .coordinateSpace(name: "carte")
        }
    }

    /// Cartes placées à la main : leur position remplace la disposition automatique, et la carte
    /// s'agrandit pour les contenir.
    static func placed(_ map: FoldMap, layout: [String: LayoutPoint]) -> FoldMap {
        guard !layout.isEmpty else { return map }
        var map = map
        for index in map.nodes.indices {
            if let point = layout[map.nodes[index].id] {
                map.nodes[index].x = point.x
                map.nodes[index].y = point.y
            }
        }
        return fitted(map)
    }

    /// Carte en cours de déplacement, décalée sans être enregistrée.
    static func moving(_ map: FoldMap, node: String?, by offset: CGSize) -> FoldMap {
        guard let node, let index = map.nodes.firstIndex(where: { $0.id == node }) else { return map }
        var map = map
        map.nodes[index].x = max(0, map.nodes[index].x + offset.width)
        map.nodes[index].y = max(0, map.nodes[index].y + offset.height)
        return fitted(map)
    }

    private static func fitted(_ map: FoldMap) -> FoldMap {
        var map = map
        map.width = max(map.width, map.nodes.map(\.x).max() ?? 0)
        map.height = max(map.height, map.nodes.map(\.y).max() ?? 0)
        return map
    }

    /// Le schéma montre l'architecture, pas les secrets : ni leurs cartes, ni leurs liens.
    static func withoutSecrets(_ map: FoldMap) -> FoldMap {
        var map = map
        map.nodes.removeAll { $0.kind == .secret }
        map.edges.removeAll { $0.kind == .secret }
        return map
    }

    /// Plan d'un grand projet (plus de 12 services) : les services rangés en bandes par famille,
    /// les données partagées (une base utilisée par au moins 3 services) sorties du graphe et
    /// signalées par des pastilles sur les cartes, seuls les liens de service à service tracés.
    struct Board {
        struct Lane { let title: String; let frame: CGRect; let count: Int }
        var map: FoldMap
        var lanes: [Lane]
        /// Données partagées utilisées par chaque service (noms).
        var uses: [String: [String]]
        /// Nombre de services qui utilisent chaque donnée partagée.
        var usedBy: [String: Int]
    }

    static func board(_ source: FoldMap, threshold: Int = 12, perRow: Int = 6) -> Board? {
        let services = source.nodes.filter { $0.kind == .service }
        guard services.count > threshold else { return nil }
        let data = source.nodes.filter { $0.kind == .datastore }
        func users(of id: String) -> Set<String> {
            Set(source.edges.filter { $0.to == id && ($0.kind == .network || $0.kind == .dependsOn) }.map(\.from))
        }
        let hubs = Set(data.filter { users(of: $0.id).count >= 3 }.map(\.id))

        // Familles : préfixe du dépôt d'origine (svc-config → svc) ; une famille d'un seul
        // service rejoint « Autres services ».
        func family(_ node: FoldMap.Node) -> String {
            let base = node.build?.repository ?? node.name
            let parts = base.split(separator: "-")
            return parts.count >= 3 ? parts.prefix(2).joined(separator: "-") : "Autres services"
        }
        var families = Dictionary(grouping: services, by: family)
        for (key, members) in families where members.count == 1 && key != "Autres services" {
            families[key] = nil
            families["Autres services", default: []].append(contentsOf: members)
        }
        // Ordre des bandes : des points d'entrée vers le fond (colonne moyenne du noyau).
        let order = families.keys.sorted { lhs, rhs in
            let left = Double(families[lhs]!.map(\.column).reduce(0, +)) / Double(families[lhs]!.count)
            let right = Double(families[rhs]!.map(\.column).reduce(0, +)) / Double(families[rhs]!.count)
            if lhs == "Autres services" { return false }
            if rhs == "Autres services" { return true }
            return left == right ? lhs < rhs : left < right
        }

        // Arêtes conservées : de service à service, et vers les données non partagées.
        let kept = source.edges.filter { edge in
            (edge.kind == .network || edge.kind == .dependsOn) && !hubs.contains(edge.to)
                && source.nodes.contains { $0.id == edge.from && $0.kind == .service }
        }
        var lanes: [(title: String, members: [String])] = order.map { ($0, families[$0]!.map(\.id).sorted()) }
        let dataMembers = data.map(\.id).sorted { (hubs.contains($0) ? 0 : 1, $0) < (hubs.contains($1) ? 0 : 1, $1) }
        if !dataMembers.isEmpty { lanes.append(("Données partagées", dataMembers)) }

        // Ordre dans chaque bande : barycentre des voisins des autres bandes (moins de croisements).
        func positions() -> [String: Double] {
            var result: [String: Double] = [:]
            for lane in lanes { for (index, id) in lane.members.enumerated() { result[id] = Double(index % perRow) } }
            return result
        }
        for _ in 0..<3 {
            let x = positions()
            for index in lanes.indices {
                let members = lanes[index].members
                lanes[index].members = members.sorted { lhs, rhs in
                    func bary(_ id: String) -> Double {
                        let neighbours = kept.filter { $0.from == id || $0.to == id }.map { $0.from == id ? $0.to : $0.from }
                            .filter { !members.contains($0) }.compactMap { x[$0] }
                        return neighbours.isEmpty ? (x[id] ?? 0) : neighbours.reduce(0, +) / Double(neighbours.count)
                    }
                    let (a, b) = (bary(lhs), bary(rhs))
                    return a == b ? lhs < rhs : a < b
                }
            }
        }

        // Coordonnées : bandes empilées, cartes en lignes de `perRow`.
        let columnStep = 250.0, rowStep = 112.0, header = 38.0, gap = 34.0
        var map = source
        map.nodes = source.nodes.filter { $0.kind == .service || $0.kind == .datastore }
        map.edges = kept
        var resultLanes: [Board.Lane] = []
        var top = 0.0, widest = 0.0
        for lane in lanes {
            let rows = Int(ceil(Double(lane.members.count) / Double(perRow)))
            for (index, id) in lane.members.enumerated() {
                guard let at = map.nodes.firstIndex(where: { $0.id == id }) else { continue }
                map.nodes[at].x = Double(index % perRow) * columnStep
                map.nodes[at].y = top + header + Double(index / perRow) * rowStep
                widest = max(widest, map.nodes[at].x)
            }
            let width = Double(min(lane.members.count, perRow) - 1) * columnStep + 220
            let height = header + Double(rows - 1) * rowStep + 84
            resultLanes.append(.init(title: lane.title, frame: CGRect(x: -16, y: top - 6, width: width + 32, height: height + 22),
                                     count: lane.members.count))
            top += height + gap
        }
        map.width = widest
        map.height = max(0, top - gap - FoldMap.rowHeight)

        // Nom court de chaque donnée partagée, unique : `dev-stack-postgres` → `postgres`,
        // sauf si une autre donnée partagée porte le même suffixe (`local-postgres`).
        let hubNames = data.filter { hubs.contains($0.id) }.map(\.name)
        func label(_ name: String) -> String {
            let parts = name.split(separator: "-")
            for count in 1...max(parts.count, 1) {
                let candidate = parts.suffix(count).joined(separator: "-")
                if hubNames.filter({ $0 == candidate || $0.hasSuffix("-" + candidate) }).count <= 1 { return candidate }
            }
            return name
        }
        var uses: [String: [String]] = [:]
        for edge in source.edges where hubs.contains(edge.to) && (edge.kind == .network || edge.kind == .dependsOn) {
            if let name = source.nodes.first(where: { $0.id == edge.to }).map({ label($0.name) }), !(uses[edge.from] ?? []).contains(name) {
                uses[edge.from, default: []].append(name)
            }
        }
        let usedBy = Dictionary(uniqueKeysWithValues: hubs.map { ($0, users(of: $0).count) })
        return Board(map: map, lanes: resultLanes, uses: uses.mapValues { $0.sorted() }, usedBy: usedBy)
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

    /// Où poser l'étiquette d'un lien : au milieu du tracé, quelle que soit sa forme (voir le Canvas).
    private func labelPoint(_ from: FoldMap.Node, _ to: FoldMap.Node, board: Board?) -> CGPoint {
        let a = center(from), b = center(to)
        if board != nil, abs(from.y - to.y) > 60 {
            return CGPoint(x: (a.x + b.x) / 2 + 6, y: (a.y + b.y) / 2)
        }
        if board != nil, abs(from.x - to.x) > 300 {
            let lift = min(60, 18 + abs(b.x - a.x) / 20)
            return CGPoint(x: (a.x + b.x) / 2, y: a.y - Self.cardSize(from).height / 2 - lift * 0.75 - 8)
        }
        let start = anchor(from, right: true), end = anchor(to, right: false)
        return CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 9)
    }

    /// Tracé d'un lien entre deux cartes, selon la forme du schéma (le même pour le lien et pour
    /// les points qui y circulent).
    private func edgePath(_ from: FoldMap.Node, _ to: FoldMap.Node, board: Board?, free: Bool) -> Path {
        var path = Path()
        if free {
            // Étoile, cercle, constellation : trait droit d'un bord de carte à l'autre.
            let (start, end) = borders(from, to)
            path.move(to: start)
            path.addLine(to: end)
        } else if board != nil, abs(from.y - to.y) > 60 {
            // Plan en bandes : d'une bande à l'autre, le fil part du bas et arrive en haut.
            let (upper, lower) = from.y < to.y ? (from, to) : (to, from)
            let top = center(upper), bottom = center(lower)
            let start = CGPoint(x: top.x, y: top.y + Self.cardSize(upper).height / 2)
            let end = CGPoint(x: bottom.x, y: bottom.y - Self.cardSize(lower).height / 2)
            let middle = (start.y + end.y) / 2
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: start.x, y: middle), control2: CGPoint(x: end.x, y: middle))
        } else if board != nil, abs(from.x - to.x) > 300 {
            // Même rangée, cartes non voisines : arc au-dessus de la rangée plutôt qu'à
            // travers les cartes intermédiaires.
            let a = center(from), b = center(to)
            let start = CGPoint(x: a.x, y: a.y - Self.cardSize(from).height / 2)
            let end = CGPoint(x: b.x, y: b.y - Self.cardSize(to).height / 2)
            let lift = min(60, 18 + abs(b.x - a.x) / 20)
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y - lift), control2: CGPoint(x: end.x, y: end.y - lift))
        } else if from.x > to.x {
            // Appel vers une carte placée à gauche : du bord gauche de l'appelant au bord droit de l'appelé.
            let start = anchor(from, right: false), end = anchor(to, right: true)
            path.move(to: start)
            let middle = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
        } else {
            let start = anchor(from, right: true), end = anchor(to, right: false)
            path.move(to: start)
            let middle = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
        }
        return path
    }

    /// Points où le trait entre deux cartes quitte la première et touche la seconde.
    private func borders(_ from: FoldMap.Node, _ to: FoldMap.Node) -> (CGPoint, CGPoint) {
        let a = center(from), b = center(to)
        let dx = b.x - a.x, dy = b.y - a.y
        func exit(_ node: FoldMap.Node, sign: CGFloat) -> CGPoint {
            let size = Self.cardSize(node)
            let scale = min(dx == 0 ? .infinity : size.width / 2 / abs(dx), dy == 0 ? .infinity : size.height / 2 / abs(dy))
            let origin = sign > 0 ? a : b
            return CGPoint(x: origin.x + sign * dx * scale, y: origin.y + sign * dy * scale)
        }
        return (exit(from, sign: 1), exit(to, sign: -1))
    }

    /// Débit lisible d'une liaison : « 12 Ko/s · 3 conn. ».
    static func rate(_ activity: TrafficMeter.Activity) -> String {
        let bytes = activity.bytesPerSecond
        let text = bytes >= 1_048_576 ? String(format: "%.1f Mo/s", bytes / 1_048_576)
            : bytes >= 1024 ? String(format: "%.0f Ko/s", bytes / 1024) : String(format: "%.0f o/s", bytes)
        return text.replacingOccurrences(of: ".", with: ",") + (activity.connections > 0 ? " · \(activity.connections) conn." : "")
    }

    static func middle(_ points: (CGPoint, CGPoint)) -> CGPoint {
        CGPoint(x: (points.0.x + points.1.x) / 2, y: (points.0.y + points.1.y) / 2 - 9)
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
            HStack(spacing: 6) {
                Circle().fill(Kami.kin).frame(width: 7, height: 7)
                Text("appel en direct")
            }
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
    /// Schéma calculé pour un commit et une forme.
    struct Drawing {
        let full: FoldMap
        let visible: FoldMap
        let board: Board?
        let map: FoldMap
        let chosen: FoldMap.Arrangement

        /// Derniers schémas calculés (quelques-uns : une branche, la précédente).
        final class Memo: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(key: String, drawing: Drawing)] = []

            func drawing(head: UUID, shape: FoldMap.Arrangement, revisions: [String: String],
                         make: ([String: String]) -> Drawing) -> Drawing {
                let key = "\(head)|\(shape.rawValue)|" + revisions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                if let hit = lock.withLock({ entries.first { $0.key == key }?.drawing }) { return hit }
                let drawing = make(revisions)
                lock.withLock {
                    entries.insert((key, drawing), at: 0)
                    if entries.count > 8 { entries.removeLast() }
                }
                return drawing
            }
        }
        static let memo = Memo()
    }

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

/// Liste des branches, tags et commits proposés sous le champ de la référence : un clic (ou Entrée)
/// remplit le champ.
private struct ReferenceList: View {
    let references: [GitReference]
    let highlighted: Int
    let choose: (GitReference) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(references.enumerated()), id: \.element.id) { index, reference in
                        Button { choose(reference) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(reference.name)
                                    .font(Kami.mono(12))
                                    .foregroundStyle(Kami.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(reference.detail.isEmpty ? reference.kind.title : "\(reference.kind.title) · \(reference.detail)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Kami.inkFaint)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(index == highlighted ? Kami.kin.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(4)
            }
            .frame(height: min(CGFloat(references.count) * 40 + 8, 280))
            .onChange(of: highlighted) { _, index in proxy.scrollTo(index) }
        }
        .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Kami.board, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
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
    /// Données partagées utilisées (plan des grands projets) : pastilles au lieu de fils.
    var uses: [String] = []
    /// Pour une donnée partagée : nombre de services qui l'utilisent.
    var usedBy: Int?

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
                        Circle().fill(Self.dot(container)).frame(width: 7, height: 7)
                            .help(container?.vitality.label ?? "arrêté")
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
                    if uses.isEmpty {
                        Text(detail).font(.system(size: 11))
                            .foregroundStyle(container?.vitality.isFailing == true ? Kami.removed : Kami.inkFaint).lineLimit(1)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(uses.prefix(3), id: \.self) { name in
                                Text(name)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Kami.paper(3).face)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Kami.paper(3).face.opacity(0.14), in: Capsule())
                                    .lineLimit(1)
                            }
                            if uses.count > 3 { Text("+\(uses.count - 3)").font(.system(size: 10)).foregroundStyle(Kami.inkFaint) }
                        }
                        .help("Données partagées : \(uses.joined(separator: ", "))")
                    }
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
        if let usedBy { return "\(node.image ?? "") · \(usedBy) services" }
        if let build = node.build {
            // Dépôt d'origine (et dossier dans un monorepo), puis la référence construite.
            let path = build.context == "." ? "" : "/\(build.context)"
            return "\(build.repository ?? "build")\(path)" + (build.ref.map { " @\($0)" } ?? "")
        }
        return node.image ?? ""
    }

    /// Pastille d'état : vert en marche (ou sain), ambre au démarrage, rouge en échec, gris sinon.
    static func dot(_ container: Container?) -> Color {
        guard let vitality = container?.vitality else { return Kami.inkFaint }
        if vitality.isFailing { return Kami.removed }
        switch vitality {
        case .running, .healthy: return Kami.paper(1).face
        case .starting: return Kami.paper(2).face
        default: return Kami.inkFaint
        }
    }

    private var detail: String {
        var parts: [String] = [container?.vitality.label ?? "arrêté"]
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
    /// Branches, tags et commits du dépôt du service, proposés pendant la saisie de la référence.
    @State private var references: [GitReference] = []
    @State private var showReferences = false
    @State private var highlighted = 0
    @FocusState private var refFocused: Bool

    /// Suggestions affichées : celles qui correspondent à la saisie, 40 au plus.
    private var shownReferences: [GitReference] { Array(references.filter { $0.matches(ref) }.prefix(40)) }

    private func choose(_ reference: GitReference) {
        ref = reference.name
        showReferences = false
        highlighted = 0
    }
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
                if let container { ServiceTools(container: container) }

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
                                .focused($refFocused)
                                .onChange(of: ref) { _, _ in
                                    if refFocused { showReferences = true; highlighted = 0 }
                                }
                                .onChange(of: refFocused) { _, focused in showReferences = focused }
                                .onKeyPress(.downArrow) {
                                    guard showReferences else { return .ignored }
                                    highlighted = min(highlighted + 1, max(shownReferences.count - 1, 0)); return .handled
                                }
                                .onKeyPress(.upArrow) {
                                    guard showReferences else { return .ignored }
                                    highlighted = max(highlighted - 1, 0); return .handled
                                }
                                .onKeyPress(.return) {
                                    guard showReferences, shownReferences.indices.contains(highlighted) else { return .ignored }
                                    choose(shownReferences[highlighted]); return .handled
                                }
                                .onKeyPress(.escape) {
                                    guard showReferences else { return .ignored }
                                    showReferences = false; return .handled
                                }
                                .overlay(alignment: .topLeading) {
                                    if showReferences, !shownReferences.isEmpty {
                                        ReferenceList(references: shownReferences, highlighted: highlighted, choose: choose)
                                            .offset(y: 34)
                                    }
                                }
                                .zIndex(10)
                                .task(id: build.repository) { await loadReferences(repository: build.repository) }
                            Button("Déployer") { deployRef() }
                                .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                                .disabled(ref == (build.ref ?? ""))
                                .help("Enregistre une version de « \(flap.name) » où ce seul service est construit depuis cette référence")
                        }
                        Text("Vide : le dossier de travail du dépôt.").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
                        Toggle(isOn: Binding(get: { build.live == true }, set: { setLive($0) })) {
                            Text("Mode direct : code monté, rechargé à chaud").font(.system(size: 12))
                        }
                        .toggleStyle(.switch).controlSize(.mini)
                        .help("L'image ne contient que les dépendances, partagée par les branches au même verrou ; le dossier du code est monté au lancement (Docker seulement)")
                    }
                    // La liste des références passe au-dessus des sections suivantes.
                    .zIndex(showReferences ? 1 : 0)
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

                if let container {
                    section("Journaux") { ServiceLogs(container: container) }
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

    /// Références du dépôt du service, lues hors du fil de l'interface (git peut prendre un instant).
    private func loadReferences(repository: String?) async {
        guard let repository, let sheet = table.selectedSheet,
              let path = table.reams(of: sheet).first(where: { $0.name == repository })?.path else { return }
        references = await Task.detached { (try? GitRepository(path: path).references()) ?? [] }.value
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

    private func setLive(_ live: Bool) {
        let message = live ? "\(node.name) : mode direct (code monté)" : "\(node.name) : image complète"
        error = table.updateService(node.name, on: flap, message: message) { spec in
            guard var recipe = try BuildRecipe(spec: .object(spec)) else { return }
            recipe.live = live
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

    /// Lecture du trousseau hors du fil de l'interface : une demande d'accès ou un trousseau lent
    /// ne fige pas l'app.
    private func refresh() {
        let scope = scope, name = name
        Task {
            let present = await Task.detached { ((try? KeychainSecretStore().value(project: scope, name: name)) ?? nil) != nil }.value
            isSet = present
        }
    }

    private func save() {
        guard !value.isEmpty else { return }
        let stored = (try? KeychainSecretStore().store(value, project: scope, name: name)) != nil
        value = ""
        isSet = isSet || stored
        saved = stored
    }
}

/// Bande d'une famille de services dans le plan d'un grand projet.
private struct LaneFrame: View {
    let lane: GraphView.Board.Lane
    let inset: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Kami.ink.opacity(0.025))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Kami.crease.opacity(0.7)))
                .frame(width: lane.frame.width, height: lane.frame.height)
            HStack(spacing: 6) {
                Text(lane.title).font(Kami.mincho(13, bold: true)).foregroundStyle(Kami.inkSoft)
                Text("\(lane.count)").font(.system(size: 11)).foregroundStyle(Kami.inkFaint)
            }
            .padding(.leading, 16).padding(.top, 10)
        }
        .offset(x: inset.x + lane.frame.minX, y: inset.y + lane.frame.minY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
