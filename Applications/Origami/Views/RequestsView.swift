import OrigamiBranching
import OrigamiDiff
import OrigamiDomain
import OrigamiMerge
import OrigamiPress
import SwiftUI

extension InterlockRequest.Status {
    var label: String {
        switch self {
        case .open: "Ouverte"
        case .merged: "Fusionnée"
        case .closed: "Fermée"
        }
    }

    var paper: Kami.Paper {
        switch self {
        case .open: Kami.paper(0)
        case .merged: Kami.paper(1)
        case .closed: Kami.nezumi
        }
    }
}

/// Les demandes de fusion d'un projet : liste à gauche, demande sélectionnée à droite.
struct RequestsView: View {
    @Environment(FoldingTable.self) private var table
    @State private var showAll = false

    var body: some View {
        if let sheet = table.selectedSheet {
            let requests = table.requests(of: sheet).filter { showAll || $0.status == .open }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        ChoiceButton(title: "Ouvertes", isOn: !showAll) { showAll = false }
                        ChoiceButton(title: "Toutes", isOn: showAll) { showAll = true }
                        Spacer()
                        Button { table.presentation = .newRequest(source: table.selectedFlap?.name) } label: {
                            Label("Nouvelle demande", systemImage: "plus")
                        }
                        .buttonStyle(ToolButtonStyle())
                        .help("Nouvelle demande de fusion (⇧⌘M)")
                    }
                    .padding(16)
                    CreaseRule(axis: .horizontal)
                    if requests.isEmpty {
                        EmptyState(
                            title: showAll ? "Aucune demande" : "Aucune demande ouverte",
                            message: "Proposez de fusionner une branche : la demande montre ses changements, ses vérifications et sa discussion avant la fusion.",
                            action: ("Nouvelle demande", { table.presentation = .newRequest(source: table.selectedFlap?.name) })
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(requests) { request in
                                    RequestRow(request: request, isSelected: table.selectedRequest == request.number)
                                        .onTapGesture { table.selectedRequest = request.number }
                                }
                            }
                            .padding(10)
                        }
                    }
                }
                .frame(width: 300)
                .background(Kami.board)
                CreaseRule(axis: .vertical)
                if let number = table.selectedRequest ?? requests.first?.number,
                   let request = table.requests(of: sheet).first(where: { $0.number == number }) {
                    RequestDetail(request: request)
                        .id("\(request.id)-\(table.revision)")
                } else {
                    EmptyState(title: "Aucune demande sélectionnée", message: "Choisissez une demande dans la liste.")
                }
            }
        }
    }
}

private struct RequestRow: View {
    @Environment(FoldingTable.self) private var table
    let request: InterlockRequest
    let isSelected: Bool

    var body: some View {
        let names = table.flapNames(of: request)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(request.title).font(Kami.font(13.5, isSelected ? .bold : .regular)).lineLimit(2)
                Text("#\(request.number) · \(names.source) → \(names.target)")
                    .font(Kami.font(11.5))
                    .foregroundStyle(Kami.inkSoft)
                Text("\(request.status.label), \(request.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(Kami.font(11))
                    .foregroundStyle(Kami.inkFaint)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Kami.sheet)
                    .overlay(alignment: .leading) { Rectangle().fill(Kami.kin).frame(width: 2) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Page d'une demande : description, vérifications, changements, conflits, discussion, actions.
private struct RequestDetail: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @State private var testing = false
    let request: InterlockRequest
    @State private var choices: [String: MendChoice] = [:]
    @State private var draft = ""
    @State private var merging = false
    /// Plans de fusion et vérifications : trois fusions à trois voies et des lectures du catalogue,
    /// recalculées quand la demande, les résolutions ou le catalogue changent, pas à chaque frappe
    /// dans le message.
    @State private var analysis = Analysis()

    struct Analysis {
        var plan: Result<InterlockPlan, Error>?
        var bare: InterlockPlan?
        var checks: [RequestCheck] = []
    }

    private struct AnalysisKey: Equatable {
        let request: InterlockRequest.ID
        let status: InterlockRequest.Status
        let choices: [String: MendChoice]
        let revision: Int
    }

    var body: some View {
        let names = table.flapNames(of: request)
        let paper = request.status.paper
        let mends = choices.compactMapValues(\.mend)
        let plan = analysis.plan
        let bare = analysis.bare
        let unresolved = (try? plan?.get())?.result.tears ?? []
        let checks = analysis.checks

        ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // En-tête
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(request.status.label)
                                .font(Kami.font(11.5, .bold))
                                .foregroundStyle(paper.face)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(paper.face.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                            Text(verbatim: "#\(request.number)").font(Kami.mono(12)).foregroundStyle(Kami.inkSoft)
                        }
                        Text(request.title)
                            .font(Kami.mincho(26, bold: true, relativeTo: .title))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(request.author) propose de fusionner \(names.source) dans \(names.target), \(request.createdAt.formatted(.relative(presentation: .named)))")
                            .font(Kami.font(12))
                            .foregroundStyle(Kami.inkSoft)
                        if !request.body.isEmpty {
                            Text(request.body).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if !checks.isEmpty {
                        Block(title: "Vérifications") {
                            if request.status == .open {
                                HStack(spacing: 10) {
                                    Button(testing ? "Essai en cours…" : "Lancer l'essai") {
                                        guard let engine = desk.engine else { return }
                                        testing = true
                                        Task {
                                            await table.runTrial(request, engine: engine)
                                            testing = false
                                        }
                                    }
                                    .buttonStyle(PaperButtonStyle())
                                    .disabled(testing || desk.engine == nil)
                                    .help(desk.engine == nil ? "Démarrez d'abord le moteur" : "Démarre l'environnement fusionné à part, vérifie qu'il est stable, puis le supprime")
                                    if testing { ProgressView().controlSize(.small) }
                                }
                            }
                            ForEach(checks) { check in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: check.status == .passed ? "checkmark" : (check.status == .failed ? "xmark" : "ellipsis"))
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(check.status == .passed ? Kami.added : (check.status == .failed ? Kami.removed : Kami.kin))
                                        .frame(width: 14)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(check.title).font(Kami.font(13, .semibold))
                                        Text(check.detail).font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
                                    }
                                }
                            }
                            if request.status == .open, table.hasSchemaCheck(request) {
                                SchemaCheckRow(request: request)
                            }
                        }
                    }

                    if case .success(let result) = plan, let target = table.selectedSheet.flatMap({ s in table.flaps(of: s).first { $0.id == request.targetFlapID } }),
                       let row = table.rows.first(where: { $0.crease.id == target.headCreaseID }), let before = table.pattern(of: row.crease) {
                        Block(title: "Changements sur \(names.target)") {
                            DiagramView(diagram: Diagrammer.diagram(from: before, to: result.result.pattern),
                                        emptyMessage: "La fusion ne change pas la configuration de la cible.")
                        }
                    }

                    if let bare, !bare.result.tears.isEmpty {
                        Block(title: "Conflits") {
                            TearsView(tears: bare.result.tears, choices: $choices)
                        }
                    }

                    Discussion(request: request)

                    if request.status == .open {
                        Block(title: "Votre message") {
                            TextEditor(text: $draft)
                                .font(Kami.font(13))
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(minHeight: 70)
                                .background(Kami.board, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Kami.crease))
                            HStack(spacing: 8) {
                                Button("Commenter") { if table.comment(on: request, draft) { draft = "" } }
                                    .buttonStyle(PaperButtonStyle())
                                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Approuver") { table.review(request, verdict: .approved, draft); draft = "" }
                                    .buttonStyle(PaperButtonStyle())
                                Button("Demander des changements") { table.review(request, verdict: .changesRequested, draft); draft = "" }
                                    .buttonStyle(PaperButtonStyle())
                                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    .help("Expliquez ce qu'il faut changer")
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        switch request.status {
                        case .open:
                            Button(merging ? "Fusion…" : "Fusionner dans \(names.target)") {
                                merging = true
                                Task {
                                    _ = await table.merge(request, mends: mends)
                                    merging = false
                                }
                            }
                            .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                            .disabled(merging || !unresolved.isEmpty || (try? plan?.get()) == nil)
                            .help(unresolved.isEmpty ? "Crée le commit de merge sur \(names.target)" : "Résolvez d'abord les conflits")
                            Button("Fermer sans fusionner") { table.setOpen(request, false) }
                                .buttonStyle(PaperButtonStyle())
                        case .closed:
                            Button("Rouvrir") { table.setOpen(request, true) }
                                .buttonStyle(PaperButtonStyle())
                        case .merged:
                            if let crease = request.mergedCreaseID {
                                Label("Fusionnée par le commit \(String(crease.uuidString.prefix(8)).lowercased())", systemImage: "checkmark")
                                    .font(Kami.font(13, .bold))
                                    .foregroundStyle(Kami.added)
                            }
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Kami.board)
        .onChange(of: AnalysisKey(request: request.id, status: request.status, choices: choices, revision: table.revision), initial: true) {
            let open = request.status == .open
            analysis = Analysis(plan: open ? table.plan(of: request, mends: choices.compactMapValues(\.mend)) : nil,
                                bare: open ? try? table.plan(of: request, mends: [:]).get() : nil,
                                checks: table.checks(of: request))
        }
    }
}

/// Vérification « Schéma des bases » : informative, jamais bloquante. Le diff demande que les deux
/// branches tournent, il est donc calculé à la demande ; le code est celui de la CLI (OrigamiPress).
private struct SchemaCheckRow: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    let request: InterlockRequest
    @State private var diagram: SchemaDiagram?
    @State private var comparing = false

    var body: some View {
        let check = diagram.map(SchemaCheck.check)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol(check?.status))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(check?.status == .passed ? Kami.added : Kami.kin)
                    .frame(width: 14)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Schéma des bases").font(Kami.font(13, .semibold))
                    Text(check?.detail ?? "Compare les schémas Postgres des deux branches en marche (pg_dump --schema-only). Informatif : la fusion n'est jamais bloquée.")
                        .font(Kami.font(12))
                        .foregroundStyle(Kami.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if comparing { ProgressView().controlSize(.small) }
                Button(diagram == nil ? "Comparer les schémas" : "Comparer à nouveau") {
                    comparing = true
                    Task {
                        diagram = await table.schemaDiagram(of: request, engine: desk.engine)
                        comparing = false
                    }
                }
                .buttonStyle(PaperButtonStyle())
                .disabled(comparing)
                .help(desk.engine == nil ? "Le moteur est arrêté : rien ne sera comparé" : "Les deux branches doivent être en marche")
            }
            if let diagram {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagram.entries, id: \.service) { entry in
                        SchemaEntryView(entry: entry)
                    }
                }
                .padding(.leading, 24)
            }
        }
    }

    private func symbol(_ status: RequestCheck.Status?) -> String {
        switch status {
        case .passed?: "checkmark"
        case .info?: "info.circle"
        default: "cylinder.split.1x2"
        }
    }
}

/// Diff de schéma d'un service : instructions ajoutées en vert, retirées en rouge, ou la raison
/// pour laquelle il n'a pas été comparé.
private struct SchemaEntryView: View {
    let entry: SchemaDiagram.Entry
    @State private var expanded = false

    var body: some View {
        switch entry.comparison {
        case .notCompared(let reason):
            HStack(spacing: 8) {
                Text(entry.service).font(Kami.mono(12))
                Text("non comparé : \(reason)").font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
            }
        case .compared(let added, let removed) where added.isEmpty && removed.isEmpty:
            HStack(spacing: 8) {
                Text(entry.service).font(Kami.mono(12))
                Text("schémas identiques").font(Kami.font(12)).foregroundStyle(Kami.added)
            }
        case .compared(let added, let removed):
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(removed.enumerated()), id: \.offset) { _, line in statement(line, added: false) }
                    ForEach(Array(added.enumerated()), id: \.offset) { _, line in statement(line, added: true) }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 8) {
                    Text(entry.service).font(Kami.mono(12))
                    Text("+\(added.count)").font(Kami.mono(12)).foregroundStyle(Kami.added)
                    Text("−\(removed.count)").font(Kami.mono(12)).foregroundStyle(Kami.removed)
                    Text("instruction\(added.count + removed.count > 1 ? "s" : "")").font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
                }
            }
            .tint(Kami.kin)
        }
    }

    private func statement(_ line: String, added: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(added ? "+" : "−").font(Kami.mono(11.5)).foregroundStyle(added ? Kami.added : Kami.removed)
            Text(line)
                .font(Kami.mono(11.5))
                .foregroundStyle(added ? Kami.added : Kami.removed)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((added ? Kami.added : Kami.removed).opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// Fil de discussion : messages et revues, dans l'ordre.
private struct Discussion: View {
    @Environment(FoldingTable.self) private var table
    let request: InterlockRequest

    private struct Entry: Identifiable {
        let id: UUID
        let date: Date
        let author: String
        let text: String
        let verdict: Review.Verdict?
        let facet: String?
    }

    var body: some View {
        let timeline = table.timeline(of: request)
        let entries = (timeline.notes.map { Entry(id: $0.id, date: $0.createdAt, author: $0.author, text: $0.body, verdict: nil, facet: $0.facet) }
            + timeline.reviews.map { Entry(id: $0.id, date: $0.createdAt, author: $0.author, text: $0.body, verdict: $0.verdict, facet: nil) })
            .sorted { $0.date < $1.date }
        if !entries.isEmpty {
            Block(title: "Discussion") {
                ForEach(entries) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle()
                            .fill(entry.verdict == .approved ? Kami.added : (entry.verdict == .changesRequested ? Kami.removed : Kami.crease))
                            .frame(width: 3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.author).font(Kami.font(12.5, .bold))
                                if let verdict = entry.verdict {
                                    Text(verdict == .approved ? "a approuvé" : "demande des changements")
                                        .font(Kami.font(12))
                                        .fixedSize()
                                        .foregroundStyle(verdict == .approved ? Kami.added : Kami.removed)
                                }
                                if let facet = entry.facet {
                                    Text("sur \(facet)").font(Kami.mono(11)).foregroundStyle(Kami.inkSoft)
                                }
                                Text(entry.date.formatted(.relative(presentation: .named))).font(Kami.font(11)).foregroundStyle(Kami.inkFaint)
                            }
                            if !entry.text.isEmpty {
                                Text(entry.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Bloc titré de la page d'une demande.
private struct Block<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Kami.mincho(15, bold: true)).foregroundStyle(Kami.ink).accessibilityAddTraits(.isHeader)
            content
        }
        // Chaque bloc est une feuille d'encre posée sur la planche, comme dans la maquette.
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Création d'une demande de fusion.
struct NewRequestSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(\.dismiss) private var dismiss
    @State private var source: String
    @State private var target = ""
    @State private var title = ""
    @State private var message = ""

    init(initialSource: String?) {
        _source = State(initialValue: initialSource ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                RefMenu(selection: $source, placeholder: "Branche à fusionner", flapsOnly: true)
                Text("dans").foregroundStyle(Kami.inkSoft)
                RefMenu(selection: $target, placeholder: "Branche cible", flapsOnly: true)
            }
            Field(label: "Titre") {
                TextField("", text: $title, prompt: Text("Fusionner \(source.isEmpty ? "la branche" : source) dans \(target.isEmpty ? "la cible" : target)"))
                    .textFieldStyle(PaperFieldStyle())
            }
            Field(label: "Description") {
                TextEditor(text: $message)
                    .font(Kami.font(13))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 110)
                    .background(Kami.board.opacity(0.5))
                    .overlay(Rectangle().strokeBorder(Kami.crease))
            }
        }
        .padding(20)
        .onAppear {
            let main = table.selectedSheet.flatMap { sheet in table.flaps(of: sheet).first { $0.name == "main" } }
            target = main?.name ?? table.selectedSheet.flatMap { table.activeFlap(of: $0)?.name } ?? ""
            if source == target { source = "" }
        }
        .sheetChrome(
            title: "Nouvelle demande de fusion",
            action: "Ouvrir la demande",
            size: CGSize(width: 560, height: 0),
            disabled: source.isEmpty || target.isEmpty || source == target
        ) {
            if table.openRequest(source, into: target, title: title, body: message) { dismiss() }
        }
    }
}
