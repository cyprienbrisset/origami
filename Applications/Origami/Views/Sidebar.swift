import OrigamiDomain
import OrigamiEngine
import SwiftUI

/// Entrée de la barre latérale.
enum SidebarItem: Hashable {
    case flap(sheet: UUID, flap: UUID)
    case requests(sheet: UUID)
    case place(Place)
}

/// Barre latérale native : projets et leurs branches, demandes de fusion, écrans du moteur.
struct Sidebar: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk

    var body: some View {
        List(selection: selection) {
            Section {
                ForEach(table.sheets) { sheet in
                    DisclosureGroup(isExpanded: expanded(sheet)) {
                        ForEach(table.flaps(of: sheet)) { flap in
                            FlapRow(flap: flap, isActive: flap.id == sheet.activeFlapID)
                                .tag(SidebarItem.flap(sheet: sheet.id, flap: flap.id))
                                .contextMenu { FlapMenu(flap: flap, isActive: flap.id == sheet.activeFlapID) }
                        }
                        Label {
                            HStack {
                                Text("Demandes de fusion")
                                Spacer()
                                let open = table.openRequestCount(of: sheet)
                                if open > 0 { Text("\(open)").foregroundStyle(.secondary).monospacedDigit() }
                            }
                        } icon: {
                            Image(systemName: "arrow.triangle.pull")
                        }
                        .tag(SidebarItem.requests(sheet: sheet.id))
                    } label: {
                        Label(sheet.name, systemImage: sheet.kind == .kubernetes ? "helm" : "square.stack.3d.up")
                            .font(.system(size: 13, weight: .semibold))
                            .contextMenu {
                                Button("Nouvelle branche…") {
                                    if let active = sheet.activeFlapID { table.selection = FlapSelection(sheetID: sheet.id, flapID: active) }
                                    table.presentation = .newFlap(from: nil)
                                }
                            }
                    }
                }
            } header: {
                HStack {
                    Text("Projets")
                    Spacer()
                    Menu {
                        Button("Importer un dossier…") {
                            if let folder = ImportSheet.chooseFolder() { table.presentation = .importFolder(folder) }
                        }
                        Button("Importer depuis Git ou GitHub…") { table.presentation = .importRepositories }
                        Button("Projet vide…") { table.presentation = .newProject }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Nouveau projet")
                }
            }
            Section("Moteur") {
                ForEach([Place.containers, .images, .volumes, .networks, .sandboxes], id: \.self) { place in
                    Label {
                        HStack {
                            Text(place.title)
                            Spacer()
                            Text(count(place)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    } icon: {
                        Image(systemName: place.symbol)
                    }
                    .tag(SidebarItem.place(place))
                }
            }
        }
        .listStyle(.sidebar)
        // Sélection en or (kin), pas dans la couleur d'accent du système.
        .tint(Kami.kin)
        .accentColor(Kami.kin)
        .scrollContentBackground(.hidden)
        .background(Kami.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { EngineFooter() }
    }

    /// La sélection de la liste reflète et pilote celle de la table.
    private var selection: Binding<SidebarItem?> {
        Binding {
            switch table.place {
            case .project, .graph: table.selection.map { .flap(sheet: $0.sheetID, flap: $0.flapID) }
            case .requests: table.selectedSheet.map { .requests(sheet: $0.id) }
            case .activity: table.selection.map { .flap(sheet: $0.sheetID, flap: $0.flapID) }
            default: .place(table.place)
            }
        } set: { item in
            switch item {
            case .flap(let sheet, let flap)?:
                table.selection = FlapSelection(sheetID: sheet, flapID: flap)
                // On garde l'onglet en cours (historique ou schéma) en changeant de branche.
                if table.place != .graph { table.place = .project }
            case .requests(let sheet)?:
                if let selected = table.selection, selected.sheetID == sheet {} else if let target = table.sheets.first(where: { $0.id == sheet }),
                   let active = target.activeFlapID {
                    table.selection = FlapSelection(sheetID: sheet, flapID: active)
                }
                table.place = .requests
            case .place(let place)?:
                table.place = place
            case nil:
                break
            }
        }
    }

    private func expanded(_ sheet: Sheet) -> Binding<Bool> {
        Binding {
            table.expandedSheets.contains(sheet.id) || table.selectedSheet?.id == sheet.id
        } set: { open in
            if open { table.expandedSheets.insert(sheet.id) } else { table.expandedSheets.remove(sheet.id) }
        }
    }

    private func count(_ place: Place) -> String {
        switch place {
        case .containers:
            let visible = desk.visibleContainers
            return "\(visible.filter(\.isRunning).count)/\(visible.count)"
        case .images: return "\(desk.images.count)"
        case .volumes: return "\(desk.volumes.count)"
        case .networks: return "\(desk.networks.count)"
        case .sandboxes: return "\(desk.sandboxes.count)"
        default: return ""
        }
    }
}

/// Une branche : pastille de sa couleur, nom, et ses états (active, en marche, protégée).
private struct FlapRow: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    let flap: Flap
    let isActive: Bool

    var body: some View {
        let running = desk.runningFlaps(sheet: flap.sheetID).contains(flap.id)
        HStack(spacing: 7) {
            // Pastille de la branche, avec un halo de sa couleur (encre lumineuse sur la nuit).
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(table.paper(of: flap).face)
                .frame(width: 8, height: 8)
                .shadow(color: table.paper(of: flap).face.opacity(0.75), radius: 4)
            Text(flap.name)
                .fontWeight(isActive ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if flap.protected {
                Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                    .help("Branche protégée")
            }
            if running {
                Circle().fill(Kami.paper(1).face).frame(width: 6, height: 6)
                    .help("En marche")
            }
        }
        .help(isActive ? "\(flap.name) — branche active" : flap.name)
        .accessibilityLabel("\(flap.name)\(isActive ? ", active" : "")\(running ? ", en marche" : "")\(flap.protected ? ", protégée" : "")")
    }
}

/// Pied de barre latérale : état du moteur, mémoire, et le sceau d'Origami.
private struct EngineFooter: View {
    @Environment(EngineDesk.self) private var desk
    @Environment(EngineController.self) private var controller

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 10) {
                Hanko(glyph: "折", size: 22, tilt: -5, filled: true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 7, height: 7)
                        Text(statusText).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    }
                    if let memory = desk.memory {
                        MemoryBar(memory: memory)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    if case .connected = desk.connection {
                        Button("Arrêter le moteur") { Task { await controller.stop(); await desk.connect() } }
                    } else {
                        Button("Démarrer le moteur") { Task { await controller.start { await desk.connectIfAvailable() } } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Moteur")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    private var statusColor: Color {
        switch desk.connection {
        case .connected: .green
        case .searching: .orange
        case .unavailable: Color(nsColor: .tertiaryLabelColor)
        }
    }

    private var statusText: String {
        switch desk.connection {
        case .connected(let info): "\(info.product) \(info.version)"
        case .searching: "Recherche du moteur…"
        case .unavailable: "Moteur arrêté"
        }
    }
}

/// Mémoire de la VM : utilisée, et économisée par la fusion des pages identiques.
private struct MemoryBar: View {
    let memory: WorkshopMemory

    var body: some View {
        let total = Double(max(memory.totalBytes, 1))
        let used = min(Double(memory.usedBytes) / total, 1)
        let merged = min(Double(memory.mergedBytes) / total, 1 - used)
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Rectangle().fill(Color.secondary).frame(width: proxy.size.width * used)
                    Rectangle().fill(Color.green).frame(width: proxy.size.width * merged)
                    Spacer(minLength: 0)
                }
                .background(Kami.crease)
                .clipShape(Capsule())
            }
            .frame(height: 4)
            Text("\(memory.usedBytes.byteSize) sur \(memory.totalBytes.byteSize)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if memory.mergedBytes > 0 {
                Text("\(memory.mergedBytes.byteSize) économisés")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }
        }
        .help("Mémoire de la VM. La fusion des pages identiques (mémoire dense) économise \(memory.mergedBytes.byteSize).")
    }
}

/// Actions sur une branche (clic droit sur son noren).
struct FlapMenu: View {
    @Environment(FoldingTable.self) private var table
    let flap: Flap
    let isActive: Bool

    var body: some View {
        Button("Basculer sur cette branche") { table.checkout(flap) }
            .disabled(isActive)
        Button("Nouvelle branche depuis « \(flap.name) »…") { table.presentation = .newFlap(from: flap.name) }
        Button("Fusionner « \(flap.name) » dans…") { table.presentation = .interlock(source: flap.name) }
        Divider()
        if flap.protected {
            Button("Retirer la protection") { Task { await table.setProtected(flap, false) } }
        } else {
            Button("Protéger") { Task { await table.setProtected(flap, true) } }
        }
        Button("Renommer…") { table.prompt = NamePrompt(purpose: .rename(flap)) }
        Divider()
        Button("Supprimer", role: .destructive) { Task { await table.delete(flap) } }
            .disabled(isActive)
    }
}
