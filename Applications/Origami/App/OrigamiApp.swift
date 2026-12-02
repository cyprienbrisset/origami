import AppKit
import SwiftUI

@main
struct OrigamiApp: App {
    @State private var table = FoldingTable()
    @State private var desk = EngineDesk()
    @State private var press = PressDesk()
    @State private var controller = EngineController()

    init() {
        // Lancée hors d'un bundle .app (swift run), l'app doit se déclarer comme application régulière.
        NSApplication.shared.setActivationPolicy(.regular)
        // Couleur d'accent propre à l'app (jaune système, le plus proche de l'or kin) : la sélection
        // des listes système (barre latérale) suit l'accent de l'app, pas celui choisi dans Réglages.
        UserDefaults.standard.set(2, forKey: "AppleAccentColor")
        UserDefaults.standard.set("1.000000 0.874510 0.701961 Yellow", forKey: "AppleHighlightColor")

        // ORIGAMI_APPEARANCE=dark|light (outil de développement) l'emporte sur le réglage Apparence.
        Appearance.apply(ProcessInfo.processInfo.environment["ORIGAMI_APPEARANCE"].flatMap(Appearance.init(rawValue:))
                         ?? Appearance.stored)
    }

    var body: some Scene {
        Window("Origami", id: "main") {
            ContentView()
                .background(SettingsOpener())
                .environment(table)
                .environment(desk)
                .environment(press)
                .environment(controller)
                .task {
                    // Outils de développement : ORIGAMI_PLACE=containers|images|volumes|networks|sandboxes,
                    // ORIGAMI_SELECT_CONTAINER=<nom> pour ouvrir directement un écran du moteur.
                    let environment = ProcessInfo.processInfo.environment
                    switch environment["ORIGAMI_PLACE"] {
                    case "containers": table.place = .containers
                    case "images": table.place = .images
                    case "volumes": table.place = .volumes
                    case "networks": table.place = .networks
                    case "sandboxes": table.place = .sandboxes
                    case "requests": table.place = .requests
                    case "activity": table.place = .activity
                    case "graph": table.place = .graph
                    default: break
                    }
                    await desk.connect()
                    // ORIGAMI_START_ENGINE=1 : équivalent du bouton « Démarrer le moteur ».
                    if environment["ORIGAMI_START_ENGINE"] == "1", desk.engine == nil {
                        await controller.start { await desk.connectIfAvailable() }
                    }
                    if let name = environment["ORIGAMI_SELECT_CONTAINER"],
                       let container = desk.containers.first(where: { $0.name == name }) {
                        desk.selectedContainerID = container.id
                        await desk.refreshSelection()
                    }
                }
                .frame(minWidth: 820, minHeight: 520)
                .tint(Kami.kin)
                .onAppear {
                    NSApplication.shared.activate()
                    WindowSnapshot.scheduleIfRequested()
                    if let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_HISTORY"] {
                        WindowSnapshot.render(
                            VStack(spacing: 0) {
                                ForEach(table.rows) { HistoryRow(row: $0, isSelected: $0.crease.id == table.selectedCreaseID) }
                            }
                            .padding(14)
                            .frame(width: 600)
                            .background(Kami.board)
                            .font(Kami.font(13))
                            .foregroundStyle(Kami.ink)
                            .environment(table)
                            .environment(desk),
                            to: path
                        )
                    }
                    // ORIGAMI_SNAPSHOT_UNFOLD=<png> : planche de 5 instants du dépliage de lancement.
                    if let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_UNFOLD"] {
                        WindowSnapshot.render(
                            HStack(spacing: 8) {
                                ForEach([0.10, 0.24, 0.32, 0.45, 0.58, 0.68, 0.81, 0.95], id: \.self) { fraction in
                                    LaunchUnfold(start: Date().addingTimeInterval(-fraction * LaunchUnfold.duration))
                                        .frame(width: 300, height: 195)
                                        .background(Color(white: 0.25))
                                }
                            },
                            to: path
                        )
                        exit(0)
                    }
                    // ORIGAMI_SNAPSHOT_CRANE=<png> : la grue seule, grand format.
                    if let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_CRANE"] {
                        WindowSnapshot.render(
                            LaunchUnfold(start: Date().addingTimeInterval(-1.4)).frame(width: 900, height: 560).background(Color(white: 0.25)),
                            to: path
                        )
                        exit(0)
                    }
                    if let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_FULL"] {
                        WindowSnapshot.render(
                            ContentView().environment(table).environment(desk).environment(press).environment(controller)
                                .frame(width: 1280, height: 780),
                            to: path
                        )
                    }
                    if let sheet = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_SHEET"] {
                        table.presentation = switch sheet {
                        case "interlock": .interlock(source: "feature/cache")
                        case "compare": .compare
                        default: table.selectedFlap.map(Presentation.editor)
                        }
                    }
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 780)
        .commands { OrigamiCommands(table: table) }

        // Réglages (⌘,) : machine virtuelle, pliage profond, dossiers partagés, contexte docker.
        Settings {
            SettingsView()
                .environment(desk)
                .environment(controller)
                .foregroundStyle(Kami.ink)
                .tint(Kami.kin)
        }

        // Barre des menus : moteur, mémoire et branches en marche, à portée de clic.
        MenuBarExtra {
            MenuBarPanel()
                .environment(table)
                .environment(desk)
                .environment(press)
                .environment(controller)
                .foregroundStyle(Kami.ink)
                .tint(Kami.kin)
        } label: {
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel("Origami")
        }
        .menuBarExtraStyle(.window)
    }
}

struct OrigamiCommands: Commands {
    let table: FoldingTable

    var body: some Commands {
        CommandGroup(before: .newItem) {
            Button("Aller à…") { table.showPalette.toggle() }
                .keyboardShortcut("k")
        }
        CommandGroup(replacing: .newItem) {
            Button("Nouveau projet…") { table.presentation = .newProject }
                .keyboardShortcut("n")
            Button("Importer un dossier…") {
                if let folder = ImportSheet.chooseFolder() { table.presentation = .importFolder(folder) }
            }
            .keyboardShortcut("o")
            Button("Importer depuis Git ou GitHub…") { table.presentation = .importRepositories }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Nouvelle branche…") { table.presentation = .newFlap(from: nil) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Revoir la présentation d'Origami") { table.showOnboarding = true }
        }
        CommandGroup(after: .appSettings) {
            Button("Installer la commande origami…") {
                let outcome = CommandLineTool.install()
                table.failure = Failure(title: outcome.title, message: outcome.message)
            }
            .disabled(CommandLineTool.bundled == nil)
        }
        CommandMenu("Branche") {
            Button("Enregistrer une version…") {
                if let flap = table.selectedFlap { table.presentation = .editor(flap) }
            }
            .keyboardShortcut("s")
            .disabled(table.selectedFlap == nil)
            Button("Nouvelle demande de fusion…") { table.presentation = .newRequest(source: table.selectedFlap?.name) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
            Button("Fusionner directement…") { table.presentation = .interlock(source: nil) }
                .disabled(table.selectedSheet == nil)
            Button("Comparer…") { table.presentation = .compare }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
            Divider()
            Button("Basculer sur cette branche") {
                if let flap = table.selectedFlap { table.checkout(flap) }
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(table.selectedFlap == nil)
            Divider()
            Button("Actualiser") { table.reload() }
                .keyboardShortcut("r")
        }
    }
}

/// `ORIGAMI_SETTINGS_PANE=<onglet>` : ouvre les Réglages sur cet onglet au lancement (captures, démos).
private struct SettingsOpener: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear.task {
            guard ProcessInfo.processInfo.environment["ORIGAMI_SETTINGS_PANE"] != nil else { return }
            try? await Task.sleep(for: .milliseconds(800))
            openSettings()
        }
    }
}

/// Apparence de l'app (Réglages › Général). Direction Sumi-e : l'encre de nuit par défaut.
enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system
    static let key = "appearance"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: "Encre de nuit (sombre)"
        case .light: "Papier (clair)"
        case .system: "Comme le système"
        }
    }

    static var stored: Appearance {
        UserDefaults.standard.string(forKey: key).flatMap(Appearance.init(rawValue:)) ?? .dark
    }

    @MainActor
    static func apply(_ appearance: Appearance) {
        switch appearance {
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .system: NSApplication.shared.appearance = nil
        }
    }
}
