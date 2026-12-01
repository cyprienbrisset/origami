import OrigamiBranching
import OrigamiDomain
import SwiftUI

/// Historique de toutes les branches du projet, dessiné en diagramme de pliage.
struct HistoryView: View {
    @Environment(FoldingTable.self) private var table
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if table.selectedSheet == nil {
                EmptyState(title: "Aucune branche sélectionnée", message: "Choisissez une branche dans la barre latérale.")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(table.rows) { row in
                                HistoryRow(row: row, isSelected: row.crease.id == table.selectedCreaseID)
                                    .id(row.crease.id)
                                    .onTapGesture { table.selectedCreaseID = row.crease.id }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focused)
                    .onKeyPress(.upArrow) { move(-1, proxy) }
                    .onKeyPress(.downArrow) { move(1, proxy) }
                    .onChange(of: table.selectedCreaseID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
        .navigationTitle(table.selectedSheet?.name ?? "Origami")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup {
                Button { table.presentation = .newFlap(from: nil) } label: {
                    Label("Nouvelle branche", systemImage: "arrow.triangle.branch")
                }
                .help("Nouvelle branche (⇧⌘B)")
                Button {
                    if let flap = table.selectedFlap { table.presentation = .editor(flap) }
                } label: {
                    Label("Enregistrer une version", systemImage: "square.and.pencil")
                }
                .help("Enregistrer une version de la branche sélectionnée (⌘S)")
                .disabled(table.selectedFlap == nil)
                Button { table.presentation = .interlock(source: nil) } label: {
                    Label("Fusionner", systemImage: "arrow.triangle.merge")
                }
                .help("Fusionner une branche dans une autre (⇧⌘M)")
                Button { table.presentation = .compare } label: {
                    Label("Comparer", systemImage: "arrow.left.arrow.right")
                }
                .help("Comparer deux branches ou tags (⇧⌘D)")
            }
        }
        .disabled(table.selectedSheet == nil)
    }

    private var subtitle: String {
        guard let sheet = table.selectedSheet, let active = table.activeFlap(of: sheet) else { return "" }
        return "Branche active : \(active.name)"
    }

    private func move(_ offset: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !table.rows.isEmpty else { return .ignored }
        let current = table.rows.firstIndex { $0.crease.id == table.selectedCreaseID } ?? -1
        let next = min(max(current + offset, 0), table.rows.count - 1)
        table.selectedCreaseID = table.rows[next].crease.id
        return .handled
    }
}

struct HistoryRow: View {
    @Environment(FoldingTable.self) private var table
    let row: FoldRow
    let isSelected: Bool

    var body: some View {
        let labels = table.labels(for: row.crease)

        HStack(spacing: 6) {
            FoldLines(row: row, isSelected: isSelected)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ForEach(labels.flaps) { flap in
                        RefBadge(text: flap.name, color: Washi.lane(row.lane), filled: true, protected: flap.protected)
                    }
                    ForEach(labels.tags, id: \.name) { tag in
                        RefBadge(text: tag.name, color: Washi.lane(row.lane), filled: false, protected: false)
                    }
                    Text(row.crease.message)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text("\(row.crease.shortID)  \(row.crease.author), \(row.crease.createdAt.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
        }
        .padding(.trailing, 12)
        .frame(height: FoldLines.rowHeight)
        .background(isSelected ? Color.accentColor.opacity(0.14) : .clear)
        .contentShape(Rectangle())
        .contextMenu { CreaseMenu(crease: row.crease) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct RefBadge: View {
    let text: String
    let color: Color
    let filled: Bool
    let protected: Bool

    var body: some View {
        HStack(spacing: 3) {
            if protected { Image(systemName: "lock.fill").imageScale(.small) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .foregroundStyle(filled ? .white : color)
        .background(filled ? color : .clear, in: Capsule())
        .overlay(Capsule().strokeBorder(color, lineWidth: filled ? 0 : 1))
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
