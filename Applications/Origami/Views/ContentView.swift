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
        VStack(spacing: 0) {
            TopBar()
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: 232)
                CreaseRule(axis: .vertical)
                switch table.place {
                case .project:
                    if table.sheets.isEmpty {
                        EmptyState(
                            title: "Aucun projet versionné",
                            message: "Versionnez une stack en marche depuis l'écran Conteneurs, ou créez un projet vide.",
                            action: ("Créer un projet", { table.presentation = .newProject })
                        )
                    } else {
                        HistoryView()
                            .frame(minWidth: 380, maxWidth: .infinity)
                        DetailPane()
                            .frame(minWidth: 360, idealWidth: 440, maxWidth: 520)
                    }
                case .requests:
                    RequestsView()
                case .containers, .images, .volumes, .networks:
                    EnginePlace(place: table.place)
                }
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
        .overlay {
            if revealed, !onboardingCompleted || table.showOnboarding {
                OnboardingView {
                    onboardingCompleted = true
                    table.showOnboarding = false
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea(edges: .top)
        .sheet(item: $table.presentation) { presentation in
            Group {
                switch presentation {
                case .newProject: NewProjectSheet()
                case .newFlap(let from): NewFlapSheet(from: from)
                case .editor(let flap): CreaseEditorSheet(flap: flap)
                case .interlock(let source): InterlockSheet(initialSource: source)
                case .compare: CompareSheet()
                case .newRequest(let source): NewRequestSheet(initialSource: source)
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

// MARK: - Barre supérieure

private struct TopBar: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        HStack(spacing: 14) {
            // Place des boutons de fenêtre (fermer, réduire, agrandir).
            Color.clear.frame(width: 64)
            if table.place == .project || table.place == .requests {
                ProjectMenu()
            } else {
                Text(table.place.title).font(Kami.font(16, .bold))
            }
            Spacer()
            if table.place == .project, table.selectedSheet != nil {
                HStack(spacing: 2) {
                    Button { table.presentation = .newFlap(from: nil) } label: {
                        Label("Nouvelle branche", systemImage: "arrow.triangle.branch")
                    }
                    .help("Nouvelle branche (⇧⌘B)")
                    Button { table.presentation = .newRequest(source: table.selectedFlap?.name) } label: {
                        Label("Nouvelle demande de fusion", systemImage: "arrow.triangle.pull")
                    }
                    .help("Proposer de fusionner une branche dans une autre (⇧⌘M)")
                    Button { table.presentation = .compare } label: {
                        Label("Comparer", systemImage: "arrow.left.arrow.right")
                    }
                    .help("Comparer deux branches ou tags (⇧⌘D)")
                }
                .buttonStyle(ToolButtonStyle())
                if let flap = table.selectedFlap {
                    Button("Nouvelle version") { table.presentation = .editor(flap) }
                        .buttonStyle(PaperButtonStyle(prominence: .filled(table.paper(of: flap))))
                        .help("Enregistrer une version de « \(flap.name) » (⌘S)")
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 16)
        .frame(height: 52)
        .background(Kami.board)
        .gesture(WindowDragGesture())
        .overlay(alignment: .bottom) { CreaseRule(axis: .horizontal) }
    }
}

private struct ProjectMenu: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        Menu {
            ForEach(table.sheets) { sheet in
                Button {
                    if let active = sheet.activeFlapID { table.selection = FlapSelection(sheetID: sheet.id, flapID: active) }
                } label: {
                    Text(sheet.name)
                }
            }
            Divider()
            Button("Nouveau projet…") { table.presentation = .newProject }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(table.selectedSheet?.name ?? "Origami")
                    .font(Kami.font(16, .bold))
                if let sheet = table.selectedSheet {
                    Text(sheet.kind.label)
                        .font(Kami.font(11.5))
                        .foregroundStyle(Kami.inkSoft)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Kami.inkSoft)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Changer de projet")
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
        case .requests: "Demandes de fusion"
        }
    }

    var symbol: String {
        switch self {
        case .containers: "shippingbox"
        case .images: "square.stack.3d.down.right"
        case .volumes: "externaldrive"
        case .networks: "point.3.connected.trianglepath.dotted"
        case .project: "arrow.triangle.branch"
        case .requests: "arrow.triangle.pull"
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
                ContainersView()
                    .frame(minWidth: 520, maxWidth: .infinity)
                if let container = desk.selectedContainer {
                    ContainerDetail(container: container)
                        .id(container.id)
                        .padding(.top, 16)
                        .padding(.trailing, 18)
                        .padding(.bottom, 18)
                        .frame(minWidth: 360, idealWidth: 440, maxWidth: 520)
                }
            case .images: ImagesView()
            case .volumes: VolumesView()
            case .networks: NetworksView()
            case .project, .requests: EmptyView()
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
