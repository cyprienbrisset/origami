import OrigamiDomain
import OrigamiEngine
import SwiftUI

/// Les branches du projet, chacune une feuille de couleur. La branche active est
/// dépliée en bandeau ; les autres sont de petits carrés pliés.
struct SidebarView: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EngineSection()
                SectionTitle(text: "Projets")
                    .padding(.top, 24)
                if table.sheets.isEmpty {
                    Text("Versionnez une stack depuis Conteneurs.")
                        .font(Kami.font(12))
                        .foregroundStyle(Kami.inkFaint)
                        .padding(.horizontal, 18)
                }
                ForEach(table.sheets) { sheet in
                    SheetRow(sheet: sheet)
                    if sheet.id == table.selectedSheet?.id {
                        RequestsRow(sheet: sheet)
                        VStack(spacing: 2) {
                            ForEach(table.flaps(of: sheet)) { flap in
                                FlapTab(flap: flap, isActive: flap.id == sheet.activeFlapID)
                            }
                        }
                        .padding(.bottom, 6)
                        let tags = table.tags[sheet.id] ?? []
                        if !tags.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(tags, id: \.name) { tag in
                                    TagRow(tag: tag)
                                }
                            }
                            .padding(.bottom, 8)
                        }
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .scrollIndicators(.never)
        .background(Kami.board)
    }
}

/// Le moteur et ses écrans : conteneurs, images, volumes, réseaux.
private struct EngineSection: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(EngineController.self) private var controller

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(Kami.font(11.5, .bold))
                    .foregroundStyle(Kami.inkSoft)
                    .lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, desk.memory == nil ? 8 : 2)
            .help(helpText)
            .accessibilityElement(children: .combine)
            .contextMenu {
                if case .connected = desk.connection {
                    Button("Arrêter le moteur") {
                        Task {
                            await controller.stop()
                            await desk.connect()
                        }
                    }
                } else {
                    Button("Démarrer le moteur") { Task { await controller.start { await desk.connectIfAvailable() } } }
                }
            }
            if let memory = desk.memory {
                MemoryGauge(memory: memory)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }
            PlaceRow(place: .containers, count: containersCount)
            PlaceRow(place: .images, count: "\(desk.images.count)")
            PlaceRow(place: .volumes, count: "\(desk.volumes.count)")
            PlaceRow(place: .networks, count: "\(desk.networks.count)")
        }
    }

    private var containersCount: String {
        let visible = desk.visibleContainers
        return "\(visible.filter(\.isRunning).count)/\(visible.count)"
    }

    private var statusColor: Color {
        switch desk.connection {
        case .connected: Kami.paper(1).face
        case .searching: Kami.paper(2).face
        case .unavailable: Kami.nezumi.face
        }
    }

    private var statusText: String {
        switch desk.connection {
        case .connected(let info): "\(info.product) \(info.version)"
        case .searching: "Recherche du moteur…"
        case .unavailable: "Aucun moteur"
        }
    }

    private var helpText: String {
        if case .connected(let info) = desk.connection {
            return "\(info.os), \(info.cpus) CPU, \(info.memory.byteSize) — \(info.socketPath)"
        }
        return "Moteur compatible Docker"
    }
}

/// Mémoire de la VM : une bande de papier, la part utilisée en encre, la part économisée
/// par la fusion des pages identiques (mémoire dense) en papier plié.
private struct MemoryGauge: View {
    let memory: WorkshopMemory

    private var usedShare: Double { Double(memory.usedBytes) / Double(max(memory.totalBytes, 1)) }
    private var mergedShare: Double { Double(memory.mergedBytes) / Double(max(memory.totalBytes, 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Rectangle().fill(Kami.inkSoft).frame(width: proxy.size.width * min(usedShare, 1))
                    Rectangle().fill(Kami.paper(1).face).frame(width: proxy.size.width * min(mergedShare, max(0, 1 - usedShare)))
                    Spacer(minLength: 0)
                }
                .background(Kami.crease)
            }
            .frame(height: 4)
            Text(summary)
                .font(Kami.font(10.5))
                .foregroundStyle(Kami.inkFaint)
                .lineLimit(1)
        }
        .help("Mémoire de la VM : \(memory.usedBytes.byteSize) utilisés sur \(memory.totalBytes.byteSize). La mémoire dense fusionne les pages identiques des conteneurs : \(memory.mergedBytes.byteSize) économisés.")
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let used = "\(memory.usedBytes.byteSize) sur \(memory.totalBytes.byteSize)"
        return memory.mergedBytes > 0 ? "\(used), \(memory.mergedBytes.byteSize) économisés" : used
    }
}

private struct PlaceRow: View {
    @Environment(FoldingTable.self) private var table
    @State private var hovering = false
    let place: Place
    let count: String

    private var isSelected: Bool { table.place == place }

    var body: some View {
        Button { table.place = place } label: {
            HStack(spacing: 10) {
                Image(systemName: place.symbol)
                    .font(.system(size: 12))
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? Kami.ink : Kami.inkSoft)
                Text(place.title)
                    .font(Kami.font(13, isSelected ? .bold : .regular))
                Spacer()
                Text(count)
                    .font(Kami.font(11.5))
                    .monospacedDigit()
                    .foregroundStyle(Kami.inkFaint)
            }
            .padding(.leading, 18)
            .padding(.trailing, 16)
            .frame(height: 30)
            .background {
                if isSelected {
                    Kami.sheet.padding(.trailing, 10).shadow(color: .black.opacity(0.08), radius: 0.5, x: 0.5, y: 1)
                } else if hovering {
                    Kami.sheet.opacity(0.55).padding(.trailing, 10)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Accès aux demandes de fusion du projet, avec le nombre de demandes ouvertes.
private struct RequestsRow: View {
    @Environment(FoldingTable.self) private var table
    let sheet: Sheet

    var body: some View {
        let selected = table.place == .requests
        Button {
            table.place = .requests
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.pull")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Kami.ink : Kami.inkSoft)
                    .frame(width: 13)
                Text("Demandes de fusion")
                    .font(Kami.font(13, selected ? .bold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                let open = table.openRequestCount(of: sheet)
                if open > 0 {
                    Text(verbatim: "\(open)")
                        .font(Kami.font(11, .bold))
                        .foregroundStyle(Kami.paper(0).text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Kami.paper(0).face)
                }
            }
            .padding(.leading, 28)
            .padding(.trailing, 16)
            .frame(height: 30)
            .background(selected ? Kami.sheet.padding(.trailing, 10) : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Un projet versionné ; ses branches se déplient quand il est sélectionné.
private struct SheetRow: View {
    @Environment(FoldingTable.self) private var table
    let sheet: Sheet

    private var isSelected: Bool { table.selectedSheet?.id == sheet.id }

    var body: some View {
        Button {
            if let active = sheet.activeFlapID { table.selection = FlapSelection(sheetID: sheet.id, flapID: active) }
            table.place = .project
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Kami.inkFaint)
                    .frame(width: 12)
                Text(sheet.name)
                    .font(Kami.font(13, .bold))
                    .lineLimit(1)
                Spacer()
                Text(sheet.kind == .kubernetes ? "k8s" : "")
                    .font(Kami.font(10.5))
                    .foregroundStyle(Kami.inkFaint)
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Kami.font(11.5, .bold))
            .foregroundStyle(Kami.inkSoft)
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct FlapTab: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @State private var hovering = false
    let flap: Flap
    let isActive: Bool

    private var isSelected: Bool { table.selection?.flapID == flap.id }

    var body: some View {
        let paper = table.paper(of: flap)

        Button {
            table.selection = FlapSelection(sheetID: flap.sheetID, flapID: flap.id)
            table.place = .project
        } label: {
            HStack(spacing: 10) {
                if !isActive {
                    FoldedSquare(paper: paper, size: 13)
                }
                Text(flap.name)
                    .font(Kami.font(13, isSelected || isActive ? .bold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if desk.runningFlaps(sheet: flap.sheetID).contains(flap.id) {
                    Circle()
                        .fill(isActive ? paper.text : Kami.paper(1).face)
                        .frame(width: 6, height: 6)
                        .help("Branche en marche")
                        .accessibilityLabel("en marche")
                }
                if flap.protected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .help("Branche protégée")
                }
            }
            .foregroundStyle(isActive ? paper.text : Kami.ink)
            .padding(.leading, isActive ? 24 : 28)
            .padding(.trailing, 16)
            .frame(height: 32)
            .background {
                if isActive {
                    PaperStrip(paper: paper)
                        .padding(.trailing, 10)
                } else if isSelected {
                    Kami.sheet
                        .padding(.trailing, 10)
                        .shadow(color: .black.opacity(0.08), radius: 0.5, x: 0.5, y: 1)
                } else if hovering {
                    Kami.sheet.opacity(0.55).padding(.trailing, 10)
                }
            }
            .overlay(alignment: .leading) {
                // Repère de la branche consultée, quand elle est aussi la branche active.
                if isActive && isSelected {
                    Rectangle().fill(table.paper(of: flap).text).frame(width: 3).padding(.vertical, 8).padding(.leading, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { FlapMenu(flap: flap, isActive: isActive) }
        .accessibilityLabel("\(flap.name)\(isActive ? ", branche active" : "")\(flap.protected ? ", protégée" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(isActive ? "Branche active : ses ports sont ceux de l'hôte" : "Clic droit pour basculer sur cette branche")
    }
}

private struct TagRow: View {
    @Environment(FoldingTable.self) private var table
    let tag: Tag

    var body: some View {
        Button {
            table.selectedCreaseID = tag.creaseID
        } label: {
            HStack(spacing: 10) {
                TagMark(paper: Kami.paper(table.rowPapers[tag.creaseID].map(\.node).flatMap { $0 >= 0 ? $0 : nil }))
                Text(tag.name).font(Kami.font(13))
                Spacer()
                Text(String(tag.creaseID.uuidString.prefix(8)).lowercased())
                    .font(Kami.mono(10.5))
                    .foregroundStyle(Kami.inkFaint)
            }
            .padding(.horizontal, 18)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Afficher le commit marqué par ce tag")
    }
}

/// Étiquette de tag : petit rectangle au coin corné.
struct TagMark: View {
    let paper: Kami.Paper

    var body: some View {
        ZStack {
            DogEarShape(fold: 4).stroke(paper.face, lineWidth: 1.2)
            DogEarFlap(fold: 4).fill(paper.face)
        }
        .frame(width: 13, height: 10)
        .accessibilityHidden(true)
    }
}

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
