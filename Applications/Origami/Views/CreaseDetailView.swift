import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import SwiftUI

/// Colonne de droite : la feuille du commit sélectionné, posée sur la planche.
struct DetailPane: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        Group {
            if let row = table.selectedRow {
                let node = table.rowPapers[row.crease.id]?.node ?? -1
                CreaseDetailView(crease: row.crease, paper: Kami.paper(node >= 0 ? node : nil))
                    .id(row.crease.id)
            } else {
                EmptyState(title: "Aucun commit sélectionné", message: "Choisissez un commit dans l'historique pour voir sa configuration et ce qu'il change.")
            }
        }

    }
}

struct CreaseDetailView: View {
    @Environment(FoldingTable.self) private var table
    let crease: Crease
    let paper: Kami.Paper

    enum Tab: String, CaseIterable {
        case changes = "Changements"
        case configuration = "Configuration"
        case data = "Données"
    }

    /// `ORIGAMI_TAB=Données` (captures, démos) : onglet ouvert d'emblée.
    @State private var tab: Tab = ProcessInfo.processInfo.environment["ORIGAMI_TAB"].flatMap(Tab.init(rawValue:)) ?? .changes

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 18)
            tabs
                .padding(.horizontal, 20)
                .padding(.top, 16)
            Divider()
            ScrollView {
                Group {
                    switch tab {
                    case .changes:
                        if let diagram = table.changes(of: crease) {
                            DiagramView(diagram: diagram, emptyMessage: "Ce commit ne change pas la configuration.")
                        }
                    case .configuration:
                        if let pattern = table.pattern(of: crease) {
                            PatternView(pattern: pattern)
                        }
                    case .data:
                        ImprintList(crease: crease)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2.5).fill(paper.face).frame(width: 10, height: 10)
                Text(crease.kindLabel ?? "Version")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Kami.kin)
                Spacer()
                if let seal = crease.seal { Hanko(glyph: seal, size: 40, tilt: -8, filled: true) }
            }
            Text(crease.message)
                .font(Kami.mincho(19, bold: true, relativeTo: .title2))
                .lineLimit(4)
                .help(crease.message)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) { metadata }
            .font(Kami.font(12))
            .foregroundStyle(Kami.inkSoft)
            if crease.parentCreaseIDs.count == 2 {
                Text("Les changements sont affichés par rapport à la branche qui a reçu le merge.")
                    .font(Kami.font(12))
                    .lineSpacing(3)
                    .foregroundStyle(Kami.inkSoft)
            }
        }
    }

    @ViewBuilder
    private var metadata: some View {
        Text(crease.author).fixedSize()
        Text(crease.createdAt.formatted(date: .abbreviated, time: .shortened)).fixedSize()
        Text(crease.shortID)
            .font(Kami.mono(11.5))
            .textSelection(.enabled)
            .fixedSize()
    }

    /// Onglets : le choix courant est souligné d'un pli de la couleur de la branche.
    private var tabs: some View {
        HStack(spacing: 22) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button {
                    tab = item
                } label: {
                    Text(item == .data && !table.imprints(of: crease).isEmpty
                         ? "\(item.rawValue) \(table.imprints(of: crease).count)" : item.rawValue)
                        .font(Kami.font(13, tab == item ? .bold : .regular))
                        .foregroundStyle(tab == item ? Kami.ink : Kami.inkSoft)
                        .padding(.bottom, 9)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(tab == item ? Kami.kin : .clear)
                                .frame(height: 2.5)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
    }
}

/// Liste des changements entre deux configurations.
struct DiagramView: View {
    let diagram: FoldDiagram
    let emptyMessage: String

    var body: some View {
        if diagram.isEmpty {
            Text(emptyMessage)
                .foregroundStyle(Kami.inkSoft)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(diagram.steps, id: \.facetID) { step in
                    StepView(step: step)
                }
            }
        }
    }
}

private struct StepView: View {
    let step: DiagramStep

    private var color: Color {
        switch step.action {
        case .added: Kami.added
        case .removed: Kami.removed
        case .modified: Kami.modified
        }
    }

    private var verb: String {
        switch step.action {
        case .added: "ajoutée"
        case .removed: "supprimée"
        case .modified: step.isRename ? "renommée, anciennement « \(step.nameBefore ?? "") »" : "modifiée"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: step.kind.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(Kami.inkSoft)
                    Text(step.name).font(Kami.font(13.5, .bold))
                    Text(verb)
                        .font(Kami.font(12))
                        .foregroundStyle(color)
                }
                .accessibilityElement(children: .combine)
                if step.action == .modified {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                        ForEach(step.fields.filter { $0.path != .name }, id: \.path) { field in
                            GridRow {
                                Text(field.path.displayName)
                                    .font(Kami.font(12))
                                    .foregroundStyle(Kami.inkSoft)
                                ValueText(value: field.before)
                                    .strikethrough(field.before != nil, color: Kami.removed)
                                    .foregroundStyle(Kami.inkSoft)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Kami.inkFaint)
                                ValueText(value: field.after)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        // Carte d'encre posée sur la feuille du détail, comme dans la maquette Sumi-e.
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Kami.board, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ValueText: View {
    let value: JSONValue?

    var body: some View {
        Text(value.map(\.displayText) ?? "absent")
            .font(Kami.mono(12))
            .italic(value == nil)
            .textSelection(.enabled)
            // Une valeur courte (image, port) reste d'un seul tenant ; une longue se coupe au milieu.
            .lineLimit(1)
            .truncationMode(.middle)
            .help(value.map(\.displayText) ?? "absent")
    }
}

/// Configuration complète d'un commit, groupée par type de ressource.
struct PatternView: View {
    let pattern: CreasePattern

    var body: some View {
        if pattern.facets.isEmpty {
            Text("Configuration vide. Enregistrez une version pour décrire les ressources de l'environnement.")
                .foregroundStyle(Kami.inkSoft)
        } else {
            let names = pattern.facetsByID
            VStack(alignment: .leading, spacing: 24) {
                ForEach(FacetKind.allCases.filter { kind in pattern.facets.contains { $0.kind == kind } }, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: kind.symbol).font(.system(size: 12))
                            Text(kind.label).font(Kami.font(12, .bold))
                        }
                        .foregroundStyle(Kami.inkSoft)
                        .accessibilityAddTraits(.isHeader)
                        ForEach(pattern.facets.filter { $0.kind == kind }.sorted { $0.name < $1.name }) { facet in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(facet.name).font(Kami.font(13.5, .bold))
                                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                                    ForEach(FacetFields.unfold(facet).filter { $0.key.isSpec }.sorted { $0.key < $1.key }, id: \.key) { path, value in
                                        GridRow {
                                            Text(path.displayName)
                                                .font(Kami.font(12))
                                                .foregroundStyle(Kami.inkSoft)
                                            ValueText(value: value)
                                        }
                                    }
                                    if !facet.dependencies.isEmpty {
                                        GridRow {
                                            Text("dépend de")
                                                .font(Kami.font(12))
                                                .foregroundStyle(Kami.inkSoft)
                                            Text(facet.dependencies.compactMap { names[$0]?.qualifiedName }.sorted().joined(separator: ", "))
                                                .font(Kami.mono(12))
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 20)
                        }
                    }
                }
            }
        }
    }
}

extension FieldPath {
    /// Chemin affiché sans le préfixe technique `spec`.
    var displayName: String {
        isSpec && components.count > 1 ? FieldPath(Array(components.dropFirst())).description : description
    }
}

extension JSONValue {
    var displayText: String {
        if case .string(let text) = self { return text }
        return description
    }
}
