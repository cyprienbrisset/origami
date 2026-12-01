import OrigamiBranching
import OrigamiCore
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge
import SwiftUI

// MARK: - Nouveau projet

struct NewProjectSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: EnvironmentKind = .full

    var body: some View {
        Form {
            TextField("Nom", text: $name, prompt: Text("project-api"))
            Picker("Type", selection: $kind) {
                ForEach(EnvironmentKind.allCases, id: \.self) { Text($0.label) }
            }
            .pickerStyle(.radioGroup)
            Text("Le projet démarre avec une branche main vide.")
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .sheetChrome(title: "Nouveau projet", action: "Créer le projet", disabled: name.isEmpty) {
            if table.createSheet(named: name, kind: kind) { dismiss() }
        }
    }
}

// MARK: - Nouvelle branche

struct NewFlapSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var from: String
    @State private var checkout = true

    init(from: String?) {
        _from = State(initialValue: from ?? "")
    }

    var body: some View {
        Form {
            TextField("Nom", text: $name, prompt: Text("feature/auth"))
            Picker("Depuis", selection: $from) {
                Text("Branche active").tag("")
                ForEach(table.references, id: \.self) { Text($0).tag($0) }
                if !from.isEmpty, !table.references.contains(from) {
                    Text("Commit \(from.prefix(8).lowercased())").tag(from)
                }
            }
            Toggle("Basculer sur la nouvelle branche", isOn: $checkout)
        }
        .formStyle(.grouped)
        .sheetChrome(title: "Nouvelle branche", action: "Créer la branche", disabled: name.isEmpty) {
            if table.createFlap(named: name, from: from.isEmpty ? nil : from, checkout: checkout) { dismiss() }
        }
    }
}

// MARK: - Éditeur de version

struct CreaseEditorSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.dismiss) private var dismiss
    let flap: Flap
    @State private var text = ""
    @State private var message = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if flap.protected {
                Label("« \(flap.name) » est protégée : créez une branche pour la modifier, puis fusionnez-la.", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
            TextEditor(text: $text)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .frame(minHeight: 320)
            TextField("Description", text: $message, prompt: Text("Ce qui change, en une phrase"))
                .textFieldStyle(.roundedBorder)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Washi.removed)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 480)
        .onAppear { text = table.sketchText(of: flap) }
        .sheetChrome(title: "Nouvelle version de « \(flap.name) »", action: "Enregistrer la version", disabled: message.isEmpty || flap.protected) {
            error = table.commit(text, message: message, on: flap)
            if error == nil { dismiss() }
        }
    }
}

// MARK: - Comparaison

struct CompareSheet: View {
    @Environment(FoldingTable.self) private var table
    @State private var from = ""
    @State private var to = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                RefPicker(title: "De", selection: $from)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                RefPicker(title: "À", selection: $to)
            }
            .padding(16)
            Divider()
            ScrollView {
                Group {
                    if !from.isEmpty, !to.isEmpty {
                        switch table.diagram(from: from, to: to) {
                        case .success(let diagram):
                            DiagramView(diagram: diagram, emptyMessage: "Les deux configurations sont identiques.")
                        case .failure(let error):
                            Text(error.localizedDescription).foregroundStyle(Washi.removed)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 620, minHeight: 440)
        .onAppear {
            from = table.sheets.isEmpty ? "" : (table.selectedSheet.flatMap { table.activeFlap(of: $0)?.name } ?? "")
            to = table.selectedFlap?.name ?? from
        }
        .sheetChrome(title: "Comparer", action: nil, disabled: true) {}
    }
}

struct RefPicker: View {
    @Environment(FoldingTable.self) private var table
    let title: String
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(table.references, id: \.self) { Text($0).tag($0) }
        }
        .frame(maxWidth: 240)
    }
}

// MARK: - Merge

struct InterlockSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.dismiss) private var dismiss
    @State private var source: String
    @State private var target = ""
    @State private var choices: [String: MendChoice] = [:]

    init(initialSource: String?) {
        _source = State(initialValue: initialSource ?? "")
    }

    var body: some View {
        let plan = (!source.isEmpty && !target.isEmpty && source != target)
            ? table.plan(source, into: target, mends: mends)
            : nil
        let unresolved = (try? plan?.get())?.result.tears ?? []

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                RefPicker(title: "Fusionner", selection: $source)
                RefPicker(title: "dans", selection: $target)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch plan {
                    case nil:
                        Text("Choisissez deux branches différentes.").foregroundStyle(.secondary)
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(.secondary)
                    case .success(let plan):
                        if !allTears(plan).isEmpty {
                            TearsView(tears: allTears(plan), choices: $choices)
                        }
                        Text("Résultat sur « \(target) »").font(.headline)
                        DiagramView(
                            diagram: Diagrammer.diagram(from: targetPattern ?? plan.result.pattern, to: plan.result.pattern),
                            emptyMessage: "Le merge ne change pas la configuration de la cible."
                        )
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 680, minHeight: 500)
        .onAppear {
            target = table.selectedSheet.flatMap { table.activeFlap(of: $0)?.name } ?? ""
            if source.isEmpty { source = table.references.first { $0 != target } ?? "" }
        }
        .onChange(of: source) { choices = [:] }
        .onChange(of: target) { choices = [:] }
        .sheetChrome(
            title: "Fusionner",
            action: "Fusionner « \(source) » dans « \(target) »",
            disabled: plan.map { (try? $0.get()) == nil } ?? true || !unresolved.isEmpty
        ) {
            Task {
                if await table.interlock(source, into: target, mends: mends) { dismiss() }
            }
        }
    }

    private var targetPattern: CreasePattern? {
        guard let flap = table.selectedSheet.flatMap({ sheet in table.flaps(of: sheet).first { $0.name == target } }),
              let row = table.rows.first(where: { $0.crease.id == flap.headCreaseID })
        else { return nil }
        return table.pattern(of: row.crease)
    }

    /// Conflits du plan sans réparation, pour lister aussi ceux déjà résolus.
    private func allTears(_ plan: InterlockPlan) -> [Tear] {
        guard case .success(let bare) = table.plan(source, into: target, mends: [:]) else { return plan.result.tears }
        return bare.result.tears
    }

    private var mends: [String: Mend] {
        choices.compactMapValues(\.mend)
    }
}

/// Choix de résolution d'un conflit dans l'interface.
struct MendChoice: Equatable {
    enum Side: Hashable { case source, target, manual }
    var side: Side
    var manualText = ""

    var mend: Mend? {
        switch side {
        case .source: return .keepSource
        case .target: return .keepTarget
        case .manual:
            let trimmed = manualText.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            // Une saisie qui n'est pas du JSON est prise comme texte.
            let value = (try? CanonicalJSON.decode(JSONValue.self, from: Data(trimmed.utf8))) ?? .string(trimmed)
            return .manual(value)
        }
    }
}

private struct TearsView: View {
    let tears: [Tear]
    @Binding var choices: [String: MendChoice]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                tears.count == 1 ? "1 conflit à résoudre" : "\(tears.count) conflits à résoudre",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.headline)
            .foregroundStyle(Washi.kohaku)
            ForEach(tears) { tear in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "scissors").foregroundStyle(Washi.kohaku)
                        Text(title(tear)).fontWeight(.medium)
                    }
                    if tear.kind == .valueConflict {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                            GridRow { Text("Avant").foregroundStyle(.secondary); ValueText(value: tear.base) }
                            GridRow { Text("Source").foregroundStyle(.secondary); ValueText(value: tear.source) }
                            GridRow { Text("Cible").foregroundStyle(.secondary); ValueText(value: tear.target) }
                        }
                    }
                    Picker("Résolution", selection: binding(tear).side) {
                        Text("Garder la source").tag(MendChoice.Side.source)
                        Text("Garder la cible").tag(MendChoice.Side.target)
                        if tear.kind == .valueConflict {
                            Text("Autre valeur").tag(MendChoice.Side.manual)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 380)
                    if choices[tear.id]?.side == .manual {
                        TextField("Valeur", text: binding(tear).manualText, prompt: Text("4Gi"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 380)
                    }
                }
                .padding(.leading, 4)
            }
        }
    }

    private func title(_ tear: Tear) -> String {
        switch tear.kind {
        case .valueConflict: "\(tear.facetName) : \(tear.path?.displayName ?? "")"
        case .deleteModify: "\(tear.facetName) : supprimée d'un côté, modifiée de l'autre"
        case .duplicateName: "\(tear.facetName) : créée des deux côtés sous le même nom"
        case .brokenDependency: "\(tear.facetName) : dépend d'une ressource supprimée"
        }
    }

    private func binding(_ tear: Tear) -> Binding<MendChoice> {
        Binding(
            get: { choices[tear.id] ?? MendChoice(side: .target) },
            set: { choices[tear.id] = $0 }
        )
    }
}

// MARK: - Habillage commun

extension View {
    /// Titre, bouton d'annulation et bouton d'action principal d'une feuille modale.
    func sheetChrome(title: String, action: String?, disabled: Bool, perform: @escaping () -> Void) -> some View {
        modifier(SheetChrome(title: title, action: action, disabled: disabled, perform: perform))
    }
}

private struct SheetChrome: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String?
    let disabled: Bool
    let perform: () -> Void

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 16)
            content
            Divider()
            HStack {
                Spacer()
                Button(action == nil ? "Fermer" : "Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let action {
                    Button(action, action: perform)
                        .keyboardShortcut(.defaultAction)
                        .disabled(disabled)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 460)
    }
}
