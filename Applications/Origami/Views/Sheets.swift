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
        VStack(alignment: .leading, spacing: 18) {
            Field(label: "Nom") {
                TextField("", text: $name, prompt: Text("project-api"))
                    .textFieldStyle(PaperFieldStyle())
            }
            Field(label: "Type d'environnement") {
                HStack(spacing: 8) {
                    ForEach(EnvironmentKind.allCases, id: \.self) { option in
                        ChoiceButton(title: option.label, isOn: kind == option) { kind = option }
                    }
                }
            }
            Text("Le projet démarre avec une branche main vide.")
                .font(Kami.font(12))
                .foregroundStyle(Kami.inkSoft)
        }
        .padding(20)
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
        VStack(alignment: .leading, spacing: 18) {
            Field(label: "Nom") {
                TextField("", text: $name, prompt: Text("feature/auth"))
                    .textFieldStyle(PaperFieldStyle())
            }
            Field(label: "À partir de") {
                RefMenu(selection: $from, placeholder: "Branche active", extra: from.count == 36 ? from : nil)
            }
            Toggle("Basculer sur la nouvelle branche", isOn: $checkout)
                .toggleStyle(.checkbox)
                .font(Kami.font(13))
        }
        .padding(20)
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
        VStack(alignment: .leading, spacing: 14) {
            if flap.protected {
                Label("« \(flap.name) » est protégée : créez une branche pour la modifier, puis fusionnez-la.", systemImage: "lock.fill")
                    .font(Kami.font(12.5))
                    .foregroundStyle(Kami.inkSoft)
            }
            Field(label: "Configuration") {
                TextEditor(text: $text)
                    .font(Kami.mono(12.5))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Kami.board.opacity(0.5))
                    .overlay(Rectangle().strokeBorder(Kami.crease))
                    .frame(minHeight: 320)
            }
            Field(label: "Ce qui change") {
                TextField("", text: $message, prompt: Text("Passage à Postgres 17"))
                    .textFieldStyle(PaperFieldStyle())
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Kami.font(12.5))
                    .foregroundStyle(Kami.removed)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .onAppear { text = table.sketchText(of: flap) }
        .sheetChrome(
            title: "Nouvelle version de « \(flap.name) »",
            action: "Enregistrer la version",
            paper: table.paper(of: flap),
            size: CGSize(width: 680, height: 600),
            disabled: message.isEmpty || flap.protected
        ) {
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
            HStack(spacing: 12) {
                RefMenu(selection: $from, placeholder: "Choisir")
                Image(systemName: "arrow.right").foregroundStyle(Kami.inkSoft)
                RefMenu(selection: $to, placeholder: "Choisir")
            }
            .padding(20)
            CreaseRule(axis: .horizontal)
            ScrollView {
                Group {
                    if !from.isEmpty, !to.isEmpty {
                        switch table.diagram(from: from, to: to) {
                        case .success(let diagram):
                            DiagramView(diagram: diagram, emptyMessage: "Les deux configurations sont identiques.")
                        case .failure(let error):
                            Text(error.localizedDescription).foregroundStyle(Kami.removed)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            from = table.selectedSheet.flatMap { table.activeFlap(of: $0)?.name } ?? ""
            to = table.selectedFlap?.name ?? from
        }
        .sheetChrome(title: "Comparer", action: nil, size: CGSize(width: 660, height: 520), disabled: true) {}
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
        let bare = (!source.isEmpty && !target.isEmpty && source != target) ? table.plan(source, into: target, mends: [:]) : nil
        let plan = bare == nil ? nil : table.plan(source, into: target, mends: mends)
        let unresolved = (try? plan?.get())?.result.tears ?? []

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                RefMenu(selection: $source, placeholder: "Branche à fusionner", flapsOnly: true)
                Text("dans").foregroundStyle(Kami.inkSoft)
                RefMenu(selection: $target, placeholder: "Branche cible", flapsOnly: true)
            }
            .padding(20)
            CreaseRule(axis: .horizontal)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch plan {
                    case nil:
                        Text("Choisissez deux branches différentes.").foregroundStyle(Kami.inkSoft)
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(Kami.inkSoft)
                    case .success(let plan):
                        if case .success(let bare) = bare, !bare.result.tears.isEmpty {
                            TearsView(tears: bare.result.tears, choices: $choices)
                        }
                        Text("Résultat sur « \(target) »").font(Kami.font(13, .bold))
                        DiagramView(
                            diagram: Diagrammer.diagram(from: targetPattern ?? plan.result.pattern, to: plan.result.pattern),
                            emptyMessage: "Le merge ne change pas la configuration de la cible."
                        )
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            target = table.selectedSheet.flatMap { table.activeFlap(of: $0)?.name } ?? ""
            if source.isEmpty { source = flapNames.first { $0 != target } ?? "" }
        }
        .onChange(of: source) { choices = [:] }
        .onChange(of: target) { choices = [:] }
        .sheetChrome(
            title: "Fusionner",
            action: "Fusionner",
            paper: sourcePaper,
            size: CGSize(width: 720, height: 560),
            disabled: plan.map { (try? $0.get()) == nil } ?? true || !unresolved.isEmpty
        ) {
            Task {
                if await table.interlock(source, into: target, mends: mends) { dismiss() }
            }
        }
    }

    private var flapNames: [String] {
        table.selectedSheet.map { table.flaps(of: $0).map(\.name) } ?? []
    }

    private var sourcePaper: Kami.Paper {
        table.selectedSheet.flatMap { sheet in table.flaps(of: sheet).first { $0.name == source } }.map(table.paper(of:)) ?? Kami.paper(0)
    }

    private var targetPattern: CreasePattern? {
        guard let flap = table.selectedSheet.flatMap({ sheet in table.flaps(of: sheet).first { $0.name == target } }),
              let row = table.rows.first(where: { $0.crease.id == flap.headCreaseID })
        else { return nil }
        return table.pattern(of: row.crease)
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

/// Les déchirures (conflits) et leur réparation.
private struct TearsView: View {
    let tears: [Tear]
    @Binding var choices: [String: MendChoice]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                TearMark()
                Text(tears.count == 1 ? "1 conflit à résoudre" : "\(tears.count) conflits à résoudre")
                    .font(Kami.font(13, .bold))
            }
            ForEach(tears) { tear in
                VStack(alignment: .leading, spacing: 8) {
                    Text(title(tear)).font(Kami.font(13, .semibold))
                    if tear.kind == .valueConflict {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                            GridRow { Text("Avant").foregroundStyle(Kami.inkSoft); ValueText(value: tear.base) }
                            GridRow { Text("Source").foregroundStyle(Kami.inkSoft); ValueText(value: tear.source) }
                            GridRow { Text("Cible").foregroundStyle(Kami.inkSoft); ValueText(value: tear.target) }
                        }
                        .font(Kami.font(12))
                    }
                    HStack(spacing: 6) {
                        ChoiceButton(title: "Garder la source", isOn: choices[tear.id]?.side == .source) {
                            choices[tear.id] = MendChoice(side: .source)
                        }
                        ChoiceButton(title: "Garder la cible", isOn: choices[tear.id]?.side == .target) {
                            choices[tear.id] = MendChoice(side: .target)
                        }
                        if tear.kind == .valueConflict {
                            ChoiceButton(title: "Autre valeur", isOn: choices[tear.id]?.side == .manual) {
                                choices[tear.id] = MendChoice(side: .manual)
                            }
                        }
                    }
                    if choices[tear.id]?.side == .manual {
                        TextField("", text: Binding(
                            get: { choices[tear.id]?.manualText ?? "" },
                            set: { choices[tear.id]?.manualText = $0 }
                        ), prompt: Text("4Gi"))
                        .textFieldStyle(PaperFieldStyle())
                        .frame(maxWidth: 320)
                    }
                }
                .padding(.leading, 22)
            }
        }
    }

    private func title(_ tear: Tear) -> String {
        switch tear.kind {
        case .valueConflict: "\(tear.facetName) — \(tear.path?.displayName ?? "")"
        case .deleteModify: "\(tear.facetName) : supprimée d'un côté, modifiée de l'autre"
        case .duplicateName: "\(tear.facetName) : créée des deux côtés sous le même nom"
        case .brokenDependency: "\(tear.facetName) : dépend d'une ressource supprimée"
        }
    }
}

/// Marque de déchirure : un carré de papier fendu en deux.
private struct TearMark: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let left = Path { path in
                path.addLines([CGPoint(x: 0, y: 0), CGPoint(x: w * 0.55, y: 0), CGPoint(x: w * 0.4, y: h * 0.45),
                               CGPoint(x: w * 0.55, y: h * 0.6), CGPoint(x: w * 0.42, y: h), CGPoint(x: 0, y: h)])
                path.closeSubpath()
            }
            let right = Path { path in
                path.addLines([CGPoint(x: w * 0.65, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h),
                               CGPoint(x: w * 0.52, y: h), CGPoint(x: w * 0.65, y: h * 0.6), CGPoint(x: w * 0.5, y: h * 0.45)])
                path.closeSubpath()
            }
            context.fill(left, with: .color(Kami.modified))
            context.fill(right, with: .color(Kami.paper(2).shade))
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

// MARK: - Contrôles

/// Champ de formulaire : libellé au-dessus du contrôle.
struct Field<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(text: label)
            content
        }
    }
}

/// Bouton de choix exclusif : le choix courant est une feuille indigo.
struct ChoiceButton: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(PaperButtonStyle(prominence: isOn ? .filled(Kami.paper(0)) : .plain))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Sélecteur de branche ou de tag, chaque entrée précédée de son carré de papier.
struct RefMenu: View {
    @Environment(FoldingTable.self) private var table
    @Binding var selection: String
    var placeholder: String
    var flapsOnly = false
    var extra: String?

    var body: some View {
        Menu {
            if !flapsOnly && placeholder == "Branche active" {
                Button("Branche active") { selection = "" }
            }
            if let sheet = table.selectedSheet {
                Section("Branches") {
                    ForEach(table.flaps(of: sheet)) { flap in
                        Button(flap.name) { selection = flap.name }
                    }
                }
                if !flapsOnly, let tags = table.tags[sheet.id], !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags, id: \.name) { tag in
                            Button(tag.name) { selection = tag.name }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                FoldedSquare(paper: paper, size: 11)
                Text(label)
                    .font(Kami.font(13))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Kami.inkSoft)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 180, maxWidth: 260)
            .background(Kami.sheet)
            .overlay(Rectangle().strokeBorder(Kami.crease))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var label: String {
        if selection.isEmpty { return placeholder }
        if selection == extra { return "Commit \(selection.prefix(8).lowercased())" }
        return selection
    }

    private var paper: Kami.Paper {
        guard let sheet = table.selectedSheet else { return Kami.nezumi }
        if let flap = (selection.isEmpty ? table.activeFlap(of: sheet) : table.flaps(of: sheet).first { $0.name == selection }) {
            return table.paper(of: flap)
        }
        let creaseID = table.tags[sheet.id]?.first { $0.name == selection }?.creaseID ?? UUID(uuidString: selection)
        let node = creaseID.flatMap { table.rowPapers[$0]?.node } ?? -1
        return Kami.paper(node >= 0 ? node : nil)
    }
}

// MARK: - Habillage des fenêtres modales

extension View {
    /// Titre, bouton d'annulation et bouton d'action principal d'une fenêtre modale.
    func sheetChrome(
        title: String,
        action: String?,
        paper: Kami.Paper = Kami.paper(0),
        size: CGSize = CGSize(width: 480, height: 0),
        disabled: Bool,
        perform: @escaping () -> Void
    ) -> some View {
        modifier(SheetChrome(title: title, action: action, paper: paper, size: size, disabled: disabled, perform: perform))
    }
}

private struct SheetChrome: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String?
    let paper: Kami.Paper
    /// Taille de la fenêtre modale ; une hauteur nulle laisse le contenu décider.
    let size: CGSize
    let disabled: Bool
    let perform: () -> Void

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                FoldedSquare(paper: paper, size: 14)
                Text(title).font(Kami.font(15, .bold))
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            content
            CreaseRule(axis: .horizontal)
            HStack(spacing: 10) {
                Spacer()
                Button(action == nil ? "Fermer" : "Annuler") { dismiss() }
                    .buttonStyle(PaperButtonStyle())
                    .keyboardShortcut(.cancelAction)
                if let action {
                    Button(action, action: perform)
                        .buttonStyle(PaperButtonStyle(prominence: .filled(paper)))
                        .keyboardShortcut(.defaultAction)
                        .disabled(disabled)
                        .opacity(disabled ? 0.45 : 1)
                }
            }
            .padding(16)
        }
        .frame(
            minWidth: size.width,
            idealWidth: size.width,
            minHeight: size.height > 0 ? size.height : nil,
            idealHeight: size.height > 0 ? size.height : nil
        )
        .background(Kami.sheet)
    }
}
