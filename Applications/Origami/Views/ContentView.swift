import OrigamiDomain
import OrigamiEngine
import SwiftUI

/// La planche de travail : barre supérieure, branches, historique et feuille de détail.
struct ContentView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(EngineController.self) private var controller
    @State private var promptText = ""
    @AppStorage("onboarding.completed") private var onboardingCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Dépliage de lancement : la fenêtre est une feuille pliée qui s'ouvre pendant le chargement.
    @State private var launch = LaunchState()

    struct LaunchState {
        let start = Date()
        var revealed = false
        /// Les captures de développement sautent le dépliage, sauf ORIGAMI_SNAPSHOT_LAUNCH=1.
        static let skip = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT"] != nil
            && ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_LAUNCH"] != "1"
    }

    var body: some View {
        @Bindable var table = table

        let revealed = launch.revealed || LaunchState.skip
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            switch table.place {
            case .project:
                if table.sheets.isEmpty {
                    EmptyState(
                        title: "Aucun projet versionné",
                        message: "Versionnez une stack en marche depuis l'écran Conteneurs, ou créez un projet vide.",
                        action: ("Créer un projet", { table.presentation = .newProject })
                    )
                } else {
                    // Rien n'impose de largeur minimale : le détail se rétrécit, puis se masque,
                    // plutôt que de faire déborder la fenêtre.
                    GeometryReader { proxy in
                        let showsDetail = table.showInspector && proxy.size.width >= 640
                        let detailWidth = min(400, max(280, proxy.size.width * 0.38))
                        HStack(spacing: 0) {
                            HistoryView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if showsDetail {
                                Divider()
                                DetailPane()
                                    .frame(width: detailWidth)
                                    .frame(maxHeight: .infinity)
                                    .background(Kami.sheet)
                            }
                        }
                    }
                    .toolbar { ProjectToolbar() }
                        .navigationTitle(table.selectedSheet?.name ?? "Origami")
                        .navigationSubtitle(table.selectedFlap.map { "Branche \($0.name)" } ?? "")
                }
            case .graph:
                GraphView()
                    .toolbar { ProjectToolbar() }
                    .navigationTitle(table.selectedSheet?.name ?? "Origami")
                    .navigationSubtitle(table.selectedFlap.map { "Schéma de \($0.name)" } ?? "")
            case .requests:
                RequestsView()
                    .navigationTitle(table.selectedSheet?.name ?? "Origami")
                    .navigationSubtitle("Demandes de fusion")
                    .toolbar {
                        ToolbarItem(placement: .principal) { ProjectModePicker() }
                        ToolbarItem {
                            Button { table.presentation = .newRequest(source: table.selectedFlap?.name) } label: {
                                Label("Nouvelle demande", systemImage: "plus")
                            }
                            .help("Nouvelle demande de fusion (⇧⌘M)")
                        }
                    }
            case .activity:
                ActivityView()
                    .toolbar { ToolbarItem(placement: .principal) { ProjectModePicker() } }
                    .navigationTitle(table.selectedSheet?.name ?? "Origami")
                    .navigationSubtitle("Activité")
            case .containers, .images, .volumes, .networks, .sandboxes:
                EnginePlace(place: table.place)
                    .navigationTitle(table.place.title)
            }
        }
        .background(Kami.board)
        .foregroundStyle(Kami.ink)
        .font(Kami.font(13))
        .background {
            if !LaunchState.skip {
                LaunchCurtain(start: launch.start, revealed: revealed)
            }
        }
        .task {
            if !LaunchState.skip { await unfold() }
        }
        .modifier(KnownSheets())
        .overlay {
            if revealed, !onboardingCompleted || table.showOnboarding {
                OnboardingView {
                    onboardingCompleted = true
                    table.showOnboarding = false
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if table.showPalette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { table.showPalette = false }
                    CommandPalette { table.showPalette = false }
                        .padding(.top, 80)
                }
                .transition(.opacity)
            }
        }
        .sheet(item: $table.presentation) { presentation in
            Group {
                switch presentation {
                case .newProject: NewProjectSheet()
                case .newFlap(let from): NewFlapSheet(from: from)
                case .editor(let flap): CreaseEditorSheet(flap: flap)
                case .interlock(let source): InterlockSheet(initialSource: source)
                case .compare: CompareSheet()
                case .newRequest(let source): NewRequestSheet(initialSource: source)
                case .importRepositories: ImportSheet().environment(desk)
                case .importFolder(let path): ImportSheet(folder: path).environment(desk)
                }
            }
            .environment(table)
            .foregroundStyle(Kami.ink)
            .font(Kami.font(13))
            .background(Kami.sheet)
        }
        .alert(item: $table.failure) { failure in
            Alert(title: Text(failure.title), message: Text(failure.message))
        }
        .alert(item: Binding(get: { desk.failure }, set: { desk.failure = $0 })) { failure in
            Alert(title: Text(failure.title), message: Text(failure.message))
        }
        .alert(item: Binding(get: { press.failure }, set: { press.failure = $0 })) { failure in
            Alert(title: Text(failure.title), message: Text(failure.message))
        }
        .sheet(item: Binding(get: { press.secretRequest }, set: { press.secretRequest = $0 })) { request in
            SecretsSheet(request: request)
                .environment(table)
                .environment(desk)
                .environment(press)
                .foregroundStyle(Kami.ink)
                .font(Kami.font(13))
        }
        .alert(promptTitle, isPresented: promptPresented) {
            TextField("Nom", text: $promptText)
            Button("Annuler", role: .cancel) {}
            Button(promptAction) { submitPrompt() }
        } message: {
            Text(promptMessage)
        }
    }

    /// Laisse la feuille se déplier, attend la fin du premier chargement (connexion au moteur,
    /// 4 s au plus), puis révèle l'interface en fondu.
    private func unfold() async {
        let unfoldTime = reduceMotion ? 0.2 : LaunchUnfold.duration
        try? await Task.sleep(for: .seconds(unfoldTime))
        let deadline = Date().addingTimeInterval(4)
        while desk.connection == .searching, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.35)) { launch.revealed = true }
    }

    // MARK: - Saisie d'un nom

    private var promptPresented: Binding<Bool> {
        Binding(get: { table.prompt != nil }, set: { if !$0 { table.prompt = nil } })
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
        case .rename: "Minuscules, chiffres, « - », « . » et « / » pour regrouper (feature/auth)."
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

// MARK: - Barre d'outils du projet

/// Actions de la branche consultée : démarrer ou arrêter, nouvelle version, branche, demande, comparer.
private struct ProjectToolbar: ToolbarContent {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(EngineController.self) private var controller

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) { ProjectModePicker() }
        ToolbarItemGroup {
            if let sheet = table.selectedSheet, let flap = table.selectedFlap {
                let running = desk.runningFlaps(sheet: sheet.id).contains(flap.id)
                if case .connected = desk.connection {
                    if press.isBusy(sheet) {
                        ProgressView().controlSize(.small)
                    } else if running {
                        Button { Task { await press.stop(flap, in: sheet, table: table, desk: desk) } } label: {
                            Label("Arrêter", systemImage: "stop.fill")
                        }
                        .help("Arrêter « \(flap.name) »")
                    } else {
                        Button { Task { await press.start(flap, in: sheet, table: table, desk: desk) } } label: {
                            Label("Démarrer", systemImage: "play.fill")
                        }
                        .help("Démarrer « \(flap.name) » ; les services identiques à une branche en marche sont partagés")
                    }
                } else {
                    Button { Task { await controller.start { await desk.connectIfAvailable() } } } label: {
                        Label("Démarrer le moteur", systemImage: "power")
                    }
                    .disabled(controller.isBusy)
                    .help("Démarrer le moteur Origami")
                }
                Button { table.presentation = .editor(flap) } label: {
                    Label("Nouvelle version", systemImage: "square.and.pencil")
                }
                .help("Enregistrer une version de « \(flap.name) » (⌘S)")
            }
            Menu {
                Button("Nouvelle branche…") { table.presentation = .newFlap(from: nil) }
                Button("Nouvelle demande de fusion…") { table.presentation = .newRequest(source: table.selectedFlap?.name) }
                Button("Fusionner directement…") { table.presentation = .interlock(source: nil) }
                Button("Comparer…") { table.presentation = .compare }
            } label: {
                Label("Branches", systemImage: "arrow.triangle.branch")
            }
            .help("Branches et fusions")
            Button { table.showInspector.toggle() } label: {
                Label("Inspecteur", systemImage: "sidebar.trailing")
            }
            .help("Afficher ou masquer le détail du commit")
        }
    }
}

/// Les trois vues d'un projet : son historique, son schéma de connexion, ses demandes de fusion.
private struct ProjectModePicker: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        Picker("Vue du projet", selection: Binding(get: { table.place }, set: { table.place = $0 })) {
            Text("Historique").tag(Place.project)
            Text("Schéma").tag(Place.graph)
            Text("Demandes").tag(Place.requests)
            Text("Activité").tag(Place.activity)
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }
}

// MARK: - Éléments communs

/// Filet de pli entre deux zones de la planche.
struct CreaseRule: View {
    let axis: Axis

    var body: some View {
        Rectangle()
            .fill(Kami.crease)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
    }
}

struct EmptyState: View {
    let title: String
    let message: String
    var action: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            FoldedSquare(paper: Kami.paper(0), size: 44)
                .rotationEffect(.degrees(45))
                .padding(.bottom, 6)
            Text(title)
                .font(Kami.font(17, .bold))
            Text(message)
                .font(Kami.font(13))
                .foregroundStyle(Kami.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Place {
    var title: String {
        switch self {
        case .containers: "Conteneurs"
        case .images: "Images"
        case .volumes: "Volumes"
        case .networks: "Réseaux"
        case .project: "Projet"
        case .graph: "Schéma"
        case .requests: "Demandes de fusion"
        case .activity: "Activité"
        case .sandboxes: "Bacs à sable"
        }
    }

    var symbol: String {
        switch self {
        case .containers: "shippingbox"
        case .images: "square.stack.3d.down.right"
        case .volumes: "externaldrive"
        case .networks: "point.3.connected.trianglepath.dotted"
        case .project: "arrow.triangle.branch"
        case .graph: "point.3.filled.connected.trianglepath.dotted"
        case .requests: "arrow.triangle.pull"
        case .activity: "list.bullet.rectangle"
        case .sandboxes: "testtube.2"
        }
    }
}

/// Écrans du moteur : état de connexion, puis liste et, pour les conteneurs, feuille de détail.
private struct EnginePlace: View {
    @Environment(EngineDesk.self) private var desk
    let place: Place

    var body: some View {
        switch desk.connection {
        case .searching:
            ProgressView("Recherche du moteur…")
                .font(Kami.font(13))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            EngineUnavailable()
        case .connected:
            switch place {
            case .containers:
                // Même règle que l'historique : pas de largeur minimale, le détail se rétrécit puis se masque.
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ContainersView()
                            .frame(maxWidth: .infinity)
                        if let container = desk.selectedContainer, proxy.size.width >= 680 {
                            Divider()
                            ContainerDetail(container: container)
                                .id(container.id)
                                .frame(width: min(440, max(300, proxy.size.width * 0.4)))
                        }
                    }
                }
            case .images: ImagesView()
            case .volumes: VolumesView()
            case .networks: NetworksView()
            case .sandboxes: SandboxesView()
            case .project, .graph, .requests, .activity: EmptyView()
            }
        }
    }
}

private struct EngineUnavailable: View {
    @Environment(EngineDesk.self) private var desk
    @Environment(EngineController.self) private var controller

    var body: some View {
        VStack(spacing: 14) {
            Rectangle()
                .strokeBorder(Kami.nezumi.face, lineWidth: 1.5)
                .frame(width: 44, height: 44)
                .rotationEffect(.degrees(45))
                .padding(.bottom, 6)
            Text("Le moteur Origami est arrêté").font(Kami.font(17, .bold))
            Text("Le moteur fait tourner vos conteneurs dans une machine virtuelle Linux légère, sans autre logiciel. Démarrez-le pour retrouver vos conteneurs.")
                .font(Kami.font(13))
                .foregroundStyle(Kami.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            switch controller.phase {
            case .starting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Démarrage de la machine virtuelle… (1 à 2 minutes au premier lancement)")
                        .font(Kami.font(12))
                        .foregroundStyle(Kami.inkSoft)
                }
            case .failed(let message):
                Text(message).font(Kami.font(12)).foregroundStyle(Kami.removed).multilineTextAlignment(.center).frame(maxWidth: 460)
            default:
                EmptyView()
            }
            Button("Démarrer le moteur") { Task { await controller.start { await desk.connectIfAvailable() } } }
                .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                .disabled(controller.isBusy)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Tient le pupitre du moteur informé des projets du catalogue (notifications limitées à ceux-ci).
private struct KnownSheets: ViewModifier {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk

    func body(content: Content) -> some View {
        let ids = table.sheets.map(\.id)
        content.onChange(of: ids, initial: true) { desk.knownSheets = Set(ids) }
    }
}
