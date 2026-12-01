import OrigamiBranching
import OrigamiDomain
import SwiftUI

/// Historique de toutes les branches du projet, dessiné en diagramme de pliage.
struct HistoryView: View {
    @Environment(FoldingTable.self) private var table
    @FocusState private var focused: Bool

    @State private var width: CGFloat = 800

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(table.rows) { row in
                        HistoryRow(row: row, isSelected: row.crease.id == table.selectedCreaseID, columns: HistoryRow.Columns(width: width))
                            .id(row.crease.id)
                            .onTapGesture {
                                table.selectedCreaseID = row.crease.id
                                focused = true
                            }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.automatic)
            .background(alignment: .bottomTrailing) {
                // Patron de pliage de la grue en filigrane, comme dans la maquette Sumi-e.
                CreasePatternWatermark(color: Kami.ink)
                    .frame(width: 520, height: 520)
                    .opacity(0.05)
                    .offset(x: 150, y: 170)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .clipped()
            .safeAreaInset(edge: .bottom, spacing: 0) { FoldLegend() }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onChange(of: table.selectedCreaseID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityLabel("Historique")
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard !table.rows.isEmpty else { return .ignored }
        let current = table.rows.firstIndex { $0.crease.id == table.selectedCreaseID } ?? -1
        let next = min(max(current + offset, 0), table.rows.count - 1)
        table.selectedCreaseID = table.rows[next].crease.id
        return .handled
    }
}

struct HistoryRow: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfolded = true
    let row: FoldRow
    let isSelected: Bool
    var columns = Columns(width: 900)

    /// Colonnes affichées selon la largeur : le message passe toujours avant l'auteur et la date.
    struct Columns {
        let author: Bool
        let date: Bool
        init(width: CGFloat) {
            date = width >= 560
            author = width >= 720
        }
    }

    var body: some View {
        let labels = table.labels(for: row.crease)
        let papers = table.rowPapers[row.crease.id] ?? RowPapers()

        HStack(spacing: 8) {
            FoldLines(row: row, papers: papers, isSelected: isSelected)
            HStack(spacing: 6) {
                ForEach(labels.flaps) { flap in
                    FlapBadge(flap: flap, paper: table.paper(of: flap))
                }
                ForEach(labels.tags, id: \.name) { tag in
                    TagBadge(name: tag.name, paper: Kami.paper(papers.node >= 0 ? papers.node : nil))
                }
                Text(row.crease.message)
                    .font(isSelected ? Kami.mincho(14, bold: true) : .system(size: 13))
                    .foregroundStyle(Kami.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let seal = row.crease.seal { Hanko(glyph: seal, size: 15, tilt: -4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if columns.author {
                Text(row.crease.author)
                    .frame(width: 96, alignment: .leading)
                    .lineLimit(1)
            }
            if columns.date {
                Text(row.crease.createdAt.formatted(.relative(presentation: .named)))
                    .frame(width: 112, alignment: .leading)
                    .lineLimit(1)
            }
            Text(row.crease.shortID)
                .font(Kami.mono(11))
                .foregroundStyle(isSelected ? Kami.kin : Kami.inkFaint)
                .frame(width: 70, alignment: .leading)
        }
        .font(.system(size: 12))
        .foregroundStyle(Kami.inkSoft)
        .padding(.horizontal, 10)
        .frame(height: FoldLines.rowHeight)
        .background {
            if isSelected {
                // Sélection Sumi-e : lavis d'or qui s'estompe, filets d'or en haut et en bas.
                LinearGradient(colors: [Kami.kin.opacity(0.16), Kami.kin.opacity(0.02)], startPoint: .leading, endPoint: .trailing)
                    .overlay(alignment: .top) { Rectangle().fill(Kami.kin.opacity(0.4)).frame(height: 1) }
                    .overlay(alignment: .bottom) { Rectangle().fill(Kami.kin.opacity(0.4)).frame(height: 1) }
            }
        }
        .contentShape(Rectangle())
        .help("\(row.crease.message)\n\(row.crease.author), \(row.crease.createdAt.formatted(date: .abbreviated, time: .shortened))")
        .contextMenu { CreaseMenu(crease: row.crease) }
        .rotation3DEffect(.degrees(unfolded ? 0 : -88), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.6)
        .opacity(unfolded ? 1 : 0)
        .onAppear(perform: unfoldIfNew)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Le seul mouvement de l'interface : un commit qu'on vient de créer se déplie.
    private func unfoldIfNew() {
        guard row.crease.id == table.lastCreatedID, !reduceMotion else { return }
        unfolded = false
        withAnimation(.spring(response: 0.55, dampingFraction: 0.78).delay(0.05)) { unfolded = true }
    }
}

/// Légende du graphe : la notation des diagrammes de pliage.
private struct FoldLegend: View {
    var body: some View {
        HStack(spacing: 18) {
            item("main", dash: [], color: Kami.paper(0).face, width: 2)
            item("pli vallée : branche", dash: [5, 3.5], color: Kami.paper(1).face, width: 1.6)
            item("pli montagne : fusion", dash: [7, 2.5, 1.5, 2.5], color: Kami.paper(1).face, width: 1.6)
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(Kami.inkFaint)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Kami.board.opacity(0.92))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Légende : trait plein pour main, tirets pour une branche, tiret-point pour une fusion")
    }

    private func item(_ label: String, dash: [CGFloat], color: Color, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 0, y: 2)); $0.addLine(to: CGPoint(x: 22, y: 2)) }
                .stroke(color, style: StrokeStyle(lineWidth: width, dash: dash))
                .frame(width: 22, height: 4)
            Text(label)
        }
    }
}

/// Tag : étiquette bordée de la couleur de la branche.
private struct TagBadge: View {
    let name: String
    let paper: Kami.Paper

    var body: some View {
        Label(name, systemImage: "tag")
            .labelStyle(.titleAndIcon)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(paper.face)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(paper.face, lineWidth: 1))
            .fixedSize()
            .accessibilityLabel("Tag \(name)")
    }
}

private struct FlapBadge: View {
    let flap: Flap
    let paper: Kami.Paper

    var body: some View {
        HStack(spacing: 3) {
            if flap.protected { Image(systemName: "lock.fill").font(.system(size: 7.5, weight: .bold)) }
            Text(flap.name)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(paper.text)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(paper.face, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .fixedSize()
    }
}

struct CreaseMenu: View {
    @Environment(FoldingTable.self) private var table
    let crease: Crease

    var body: some View {
        Button("Nouvelle branche depuis ce commit…") { table.presentation = .newFlap(from: crease.id.uuidString) }
        Button("Poser un tag…") { table.prompt = NamePrompt(purpose: .tag(crease)) }
        if let flap = table.selectedFlap {
            Divider()
            Button("Annuler ce commit sur « \(flap.name) »") { Task { await table.revert(crease, on: flap) } }
                .disabled(crease.kind == .root)
            Button("Restaurer cette version sur « \(flap.name) »") { Task { await table.restore(crease, on: flap) } }
        }
        Divider()
        Button("Copier l'identifiant") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(crease.id.uuidString.lowercased(), forType: .string)
        }
    }
}
