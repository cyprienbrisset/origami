import OrigamiDomain
import SwiftUI

struct ContentView: View {
    @Environment(FoldingTable.self) private var table
    @State private var promptText = ""

    var body: some View {
        @Bindable var table = table

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } content: {
            HistoryView()
                .navigationSplitViewColumnWidth(min: 340, ideal: 420)
        } detail: {
            if let row = table.selectedRow {
                CreaseDetailView(crease: row.crease)
            } else if table.sheets.isEmpty {
                EmptyState(
                    title: "Aucun projet",
                    message: "Un projet regroupe les branches d'un environnement. Créez-en un pour enregistrer sa première version.",
                    action: ("Nouveau projet…", { table.presentation = .newProject })
                )
            } else {
                EmptyState(title: "Aucun commit sélectionné", message: "Choisissez un commit dans l'historique pour voir sa configuration et ses changements.")
            }
        }
        .sheet(item: $table.presentation) { presentation in
            switch presentation {
            case .newProject: NewProjectSheet()
            case .newFlap(let from): NewFlapSheet(from: from)
            case .editor(let flap): CreaseEditorSheet(flap: flap)
            case .interlock(let source): InterlockSheet(initialSource: source)
            case .compare: CompareSheet()
            }
        }
        .alert(item: $table.failure) { failure in
            Alert(title: Text(failure.title), message: Text(failure.message))
        }
        .alert(promptTitle, isPresented: promptPresented) {
            TextField("Nom", text: $promptText)
            Button("Annuler", role: .cancel) {}
            Button(promptAction) { submitPrompt() }
        } message: {
            Text(promptMessage)
        }
    }

    // MARK: - Saisie d'un nom

    private var promptPresented: Binding<Bool> {
        Binding(
            get: { table.prompt != nil },
            set: { if !$0 { table.prompt = nil } }
        )
    }

    private var promptTitle: String {
        switch table.prompt?.purpose {
        case .rename(let flap): "Renommer « \(flap.name) »"
        case .tag: "Poser un tag"
        case nil: ""
        }
    }

    private var promptAction: String {
        switch table.prompt?.purpose {
        case .rename: "Renommer"
        default: "Poser le tag"
        }
    }

    private var promptMessage: String {
        switch table.prompt?.purpose {
        case .rename: "Minuscules, chiffres, « - », « . » et « / » pour les sous-dossiers (feature/auth)."
        case .tag(let crease): "Le tag marque le commit \(crease.shortID) comme version stable. Il ne pourra plus être déplacé."
        case nil: ""
        }
    }

    private func submitPrompt() {
        let name = promptText.trimmingCharacters(in: .whitespaces)
        promptText = ""
        guard let purpose = table.prompt?.purpose, !name.isEmpty else { return }
        table.prompt = nil
        switch purpose {
        case .rename(let flap): Task { await table.rename(flap, to: name) }
        case .tag(let crease): table.tag(crease, named: name)
        }
    }
}

struct EmptyState: View {
    let title: String
    let message: String
    var action: (String, () -> Void)?

    var body: some View {
        ContentUnavailableView {
            Text(title)
        } description: {
            Text(message)
        } actions: {
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
