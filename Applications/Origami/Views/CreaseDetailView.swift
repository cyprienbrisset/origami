import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import SwiftUI

struct CreaseDetailView: View {
    @Environment(FoldingTable.self) private var table
    let crease: Crease

    enum Tab: String, CaseIterable {
        case changes = "Changements"
        case configuration = "Configuration"
    }

    @State private var tab: Tab = .changes

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
            Picker("Vue", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 280)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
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
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    CreaseMenu(crease: crease)
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                }
                .help("Actions sur ce commit")
            }
        }
    }

    @ViewBuilder
    private var metadata: some View {
        Label(crease.author, systemImage: "person").fixedSize()
        Label(crease.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "clock").fixedSize()
        HStack(spacing: 8) {
            Text(crease.shortID)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            if let kind = crease.kindLabel {
                Text(kind)
                    .padding(.horizontal, 6)
                    .background(.quaternary, in: Capsule())
            }
        }
        .fixedSize()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(crease.message)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { metadata }
                VStack(alignment: .leading, spacing: 4) { metadata }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if crease.parentCreaseIDs.count == 2 {
                Text("Merge de deux branches : les changements sont affichés par rapport à la branche cible.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 14) {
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
        case .added: Washi.added
        case .removed: Washi.removed
        case .modified: Washi.modified
        }
    }

    private var verb: String {
        switch step.action {
        case .added: "Ajoutée"
        case .removed: "Supprimée"
        case .modified: step.isRename ? "Renommée depuis « \(step.nameBefore ?? "") »" : "Modifiée"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: step.kind.symbol)
                    .frame(width: 18)
                    .foregroundStyle(color)
                Text(step.name).fontWeight(.semibold)
                Text(verb).foregroundStyle(color)
                Spacer()
            }
            .accessibilityElement(children: .combine)
            if step.action == .modified {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(step.fields.filter { $0.path != .name }, id: \.path) { field in
                        GridRow {
                            Text(field.path.displayName)
                                .foregroundStyle(.secondary)
                            ValueText(value: field.before)
                                .strikethrough(field.before != nil, color: Washi.removed)
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.right")
                                .imageScale(.small)
                                .foregroundStyle(.tertiary)
                            ValueText(value: field.after)
                        }
                    }
                }
                .padding(.leading, 26)
            }
        }
    }
}

struct ValueText: View {
    let value: JSONValue?

    var body: some View {
        Text(value.map(\.displayText) ?? "absent")
            .font(.callout.monospaced())
            .italic(value == nil)
            .textSelection(.enabled)
            .lineLimit(3)
    }
}

/// Configuration complète d'un commit, groupée par type de ressource.
struct PatternView: View {
    let pattern: CreasePattern

    var body: some View {
        if pattern.facets.isEmpty {
            Text("Configuration vide. Enregistrez une version pour décrire les ressources de l'environnement.")
                .foregroundStyle(.secondary)
        } else {
            let names = pattern.facetsByID
            VStack(alignment: .leading, spacing: 20) {
                ForEach(FacetKind.allCases.filter { kind in pattern.facets.contains { $0.kind == kind } }, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: 10) {
                        Label(kind.label, systemImage: kind.symbol)
                            .font(.headline)
                        ForEach(pattern.facets.filter { $0.kind == kind }.sorted { $0.name < $1.name }) { facet in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(facet.name).fontWeight(.medium)
                                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                                    ForEach(FacetFields.unfold(facet).filter { $0.key.isSpec }.sorted { $0.key < $1.key }, id: \.key) { path, value in
                                        GridRow {
                                            Text(path.displayName).foregroundStyle(.secondary)
                                            ValueText(value: value)
                                        }
                                    }
                                    if !facet.dependencies.isEmpty {
                                        GridRow {
                                            Text("dépend de").foregroundStyle(.secondary)
                                            Text(facet.dependencies.compactMap { names[$0]?.qualifiedName }.sorted().joined(separator: ", "))
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 26)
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
