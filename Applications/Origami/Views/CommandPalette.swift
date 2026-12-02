import SwiftUI

/// Palette de commandes (⌘K) : aller à un projet, une branche ou une vue, lancer une action, au clavier.
struct CommandPalette: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(\.openSettings) private var openSettings
    let close: () -> Void

    struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let run: () -> Void
    }

    @State private var query = ""
    @State private var cursor = 0
    @FocusState private var focused: Bool

    var body: some View {
        let entries = matches
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Kami.inkSoft)
                TextField("", text: $query, prompt: Text("Aller à une branche, une vue, ou lancer une action…"))
                    .textFieldStyle(.plain)
                    .font(Kami.font(15))
                    .focused($focused)
                    .onSubmit { run(entries) }
            }
            .padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry, selected: index == cursor)
                                .id(index)
                                .onTapGesture { cursor = index; run(entries) }
                        }
                        if entries.isEmpty {
                            Text("Aucun résultat").font(Kami.font(12.5)).foregroundStyle(Kami.inkFaint).padding(18)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
                // Liste recréée quand son contenu change (moteur connecté, recherche) : elle repart du haut.
                .id(entries.map(\.id).joined(separator: "|"))
                .onChange(of: cursor) { proxy.scrollTo(cursor) }
            }
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 12).fill(Kami.sheet))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Kami.crease))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .onAppear { focused = true }
        .onChange(of: query) { cursor = 0 }
        .onKeyPress(.downArrow) { cursor = min(cursor + 1, max(entries.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.symbol)
                .frame(width: 18)
                .foregroundStyle(selected ? Kami.kin : Kami.inkSoft)
            Text(entry.title).font(Kami.font(13.5, selected ? .semibold : .regular))
            Spacer()
            Text(entry.subtitle).font(Kami.font(11.5)).foregroundStyle(Kami.inkFaint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Kami.kin.opacity(0.13) : .clear))
        .contentShape(Rectangle())
    }

    private func run(_ entries: [Entry]) {
        guard entries.indices.contains(cursor) else { return }
        close()
        entries[cursor].run()
    }

    /// Entrées filtrées : chaque mot de la recherche doit apparaître dans le titre ou le sous-titre.
    private var matches: [Entry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        return all.filter { entry in
            let text = "\(entry.title) \(entry.subtitle)".lowercased().folding(options: .diacriticInsensitive, locale: nil)
            return words.allSatisfy { text.contains($0.folding(options: .diacriticInsensitive, locale: nil)) }
        }
    }

    private var all: [Entry] {
        var entries: [Entry] = []
        // Actions sur la branche sélectionnée.
        if let sheet = table.selectedSheet, let flap = table.selectedFlap, case .connected = desk.connection {
            let running = desk.runningFlaps(sheet: sheet.id).contains(flap.id)
            if running {
                entries.append(Entry(id: "stop", title: "Arrêter la branche \(flap.name)", subtitle: sheet.name, symbol: "stop.fill") {
                    Task { await press.stop(flap, in: sheet, table: table, desk: desk) }
                })
                entries.append(Entry(id: "snapshot", title: "Figer les données de \(flap.name)", subtitle: "instantané", symbol: "camera.aperture") {
                    Task { _ = await press.snapshot(flap, in: sheet, message: "", table: table, desk: desk) }
                })
                if desk.asleepFlaps(sheet: sheet.id).contains(flap.id) {
                    entries.append(Entry(id: "wake", title: "Réveiller \(flap.name)", subtitle: sheet.name, symbol: "sun.max") {
                        Task { await press.wake(flap, in: sheet, desk: desk) }
                    })
                } else {
                    entries.append(Entry(id: "sleep", title: "Endormir \(flap.name)", subtitle: sheet.name, symbol: "moon.zzz") {
                        Task { await press.sleep(flap, in: sheet, desk: desk) }
                    })
                }
            } else {
                entries.append(Entry(id: "start", title: "Démarrer la branche \(flap.name)", subtitle: sheet.name, symbol: "play.fill") {
                    Task { await press.start(flap, in: sheet, table: table, desk: desk) }
                })
            }
        }
        // Vues.
        let views: [(Place, String)] = [(.project, "Historique"), (.graph, "Schéma"), (.requests, "Demandes de fusion"),
                                        (.activity, "Activité"), (.containers, "Conteneurs"), (.images, "Images"),
                                        (.volumes, "Volumes"), (.networks, "Réseaux"), (.sandboxes, "Bacs à sable")]
        for (place, title) in views {
            entries.append(Entry(id: "place-\(title)", title: title, subtitle: "vue", symbol: place.symbol) { table.place = place })
        }
        // Branches de tous les projets.
        for sheet in table.sheets {
            for flap in table.flaps(of: sheet) {
                entries.append(Entry(id: "flap-\(flap.id)", title: flap.name, subtitle: "branche de \(sheet.name)", symbol: "arrow.triangle.branch") {
                    table.select(flap: flap)
                })
            }
        }
        // Actions générales.
        entries += [
            Entry(id: "new-branch", title: "Nouvelle branche…", subtitle: "⇧⌘B", symbol: "plus") { table.presentation = .newFlap(from: nil) },
            Entry(id: "new-version", title: "Enregistrer une version…", subtitle: "⌘S", symbol: "square.and.pencil") {
                if let flap = table.selectedFlap { table.presentation = .editor(flap) }
            },
            Entry(id: "new-request", title: "Nouvelle demande de fusion…", subtitle: "⇧⌘M", symbol: "arrow.triangle.pull") {
                table.presentation = .newRequest(source: table.selectedFlap?.name)
            },
            Entry(id: "compare", title: "Comparer deux branches…", subtitle: "⇧⌘D", symbol: "arrow.left.arrow.right") { table.presentation = .compare },
            Entry(id: "import-folder", title: "Importer un dossier…", subtitle: "⌘O", symbol: "folder") {
                if let folder = ImportSheet.chooseFolder() { table.presentation = .importFolder(folder) }
            },
            Entry(id: "import", title: "Importer depuis Git ou GitHub…", subtitle: "⇧⌘I", symbol: "square.and.arrow.down") { table.presentation = .importRepositories },
            Entry(id: "new-project", title: "Nouveau projet…", subtitle: "⌘N", symbol: "folder.badge.plus") { table.presentation = .newProject },
            Entry(id: "settings", title: "Réglages…", subtitle: "⌘,", symbol: "gearshape") { openSettings() },
        ]
        return entries
    }
}
