import AppKit
import SwiftUI

@main
struct OrigamiApp: App {
    @State private var table = FoldingTable()

    init() {
        // Lancée hors d'un bundle .app (swift run), l'app doit se déclarer comme application régulière.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("Origami", id: "main") {
            ContentView()
                .environment(table)
                .frame(minWidth: 980, minHeight: 600)
                .tint(Washi.ai)
                .onAppear {
                    NSApplication.shared.activate()
                    WindowSnapshot.scheduleIfRequested()
                    if let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_HISTORY"] {
                        WindowSnapshot.render(
                            VStack(spacing: 0) {
                                ForEach(table.rows) { HistoryRow(row: $0, isSelected: $0.crease.id == table.selectedCreaseID) }
                            }
                            .frame(width: 560)
                            .background(Color(nsColor: .windowBackgroundColor))
                            .environment(table),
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
        .commands { OrigamiCommands(table: table) }
    }
}

struct OrigamiCommands: Commands {
    let table: FoldingTable

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouveau projet…") { table.presentation = .newProject }
                .keyboardShortcut("n")
            Button("Nouvelle branche…") { table.presentation = .newFlap(from: nil) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
        }
        CommandMenu("Branche") {
            Button("Enregistrer une version…") {
                if let flap = table.selectedFlap { table.presentation = .editor(flap) }
            }
            .keyboardShortcut("s")
            .disabled(table.selectedFlap == nil)
            Button("Fusionner…") { table.presentation = .interlock(source: nil) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
            Button("Comparer…") { table.presentation = .compare }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(table.selectedSheet == nil)
            Divider()
            Button("Basculer sur cette branche") {
                if let flap = table.selectedFlap { table.checkout(flap) }
            }
            .keyboardShortcut("k")
            .disabled(table.selectedFlap == nil)
            Divider()
            Button("Actualiser") { table.reload() }
                .keyboardShortcut("r")
        }
    }
}
