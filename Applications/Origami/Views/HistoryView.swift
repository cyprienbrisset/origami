import OrigamiBranching
import OrigamiDomain
import SwiftUI

/// Historique de toutes les branches du projet, dessiné en diagramme de pliage.
struct HistoryView: View {
    @Environment(FoldingTable.self) private var table
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                PressStrip()
                LazyVStack(spacing: 0) {
                    ForEach(table.rows) { row in
                        HistoryRow(row: row, isSelected: row.crease.id == table.selectedCreaseID)
                            .id(row.crease.id)
                            .onTapGesture {
                                table.selectedCreaseID = row.crease.id
                                focused = true
                            }
                    }
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onChange(of: table.selectedCreaseID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
        }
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

    var body: some View {
        let labels = table.labels(for: row.crease)
        let papers = table.rowPapers[row.crease.id] ?? RowPapers()

        HStack(spacing: 8) {
            FoldLines(row: row, papers: papers, isSelected: isSelected)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ForEach(labels.flaps) { flap in
                        FlapBadge(flap: flap, paper: table.paper(of: flap))
                    }
                    ForEach(labels.tags, id: \.name) { tag in
                        TagBadge(name: tag.name, paper: Kami.paper(papers.node >= 0 ? papers.node : nil))
                    }
                    Text(row.crease.message)
                        .font(Kami.font(13.5, isSelected ? .bold : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                HStack(spacing: 10) {
                    Text(row.crease.shortID).font(Kami.mono(11))
                    Text(row.crease.author)
                    Text(row.crease.createdAt.formatted(.relative(presentation: .named)))
                }
                .font(Kami.font(11.5))
                .foregroundStyle(Kami.inkSoft)
            }
            Spacer(minLength: 8)
        }
        .padding(.trailing, 14)
        .frame(height: FoldLines.rowHeight)
        .background {
            if isSelected {
                PaperSheet(fold: 10, back: Kami.paper(papers.node >= 0 ? papers.node : nil).face) { Color.clear }
            }
        }
        .contentShape(Rectangle())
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

/// Tag : étiquette bordée de la couleur de la branche, coin corné.
private struct TagBadge: View {
    let name: String
    let paper: Kami.Paper

    var body: some View {
        Text(name)
            .font(Kami.font(11.5, .bold))
            .foregroundStyle(paper.face)
            .padding(.leading, 7)
            .padding(.trailing, 11)
            .padding(.vertical, 2)
            .background {
                ZStack {
                    DogEarShape(fold: 6).fill(Kami.sheet)
                    DogEarShape(fold: 6).stroke(paper.face, lineWidth: 1.2)
                    DogEarFlap(fold: 6).fill(paper.face)
                }
            }
            .fixedSize()
            .accessibilityLabel("Tag \(name)")
    }
}

private struct FlapBadge: View {
    let flap: Flap
    let paper: Kami.Paper

    var body: some View {
        HStack(spacing: 4) {
            if flap.protected { Image(systemName: "lock.fill").font(.system(size: 8, weight: .bold)) }
            Text(flap.name)
        }
        .font(Kami.font(11.5, .bold))
        .foregroundStyle(paper.text)
        .padding(.leading, 7)
        .padding(.trailing, 11)
        .padding(.vertical, 2.5)
        .background(PaperStrip(paper: paper))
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
