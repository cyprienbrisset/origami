import OrigamiCore
import OrigamiEngine
import SwiftUI

/// Liste des conteneurs, regroupés par stack Compose.
struct ContainersView: View {
    @Environment(EngineDesk.self) private var desk

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if desk.visibleContainers.isEmpty {
                    EmptyState(
                        title: "Aucun conteneur",
                        message: "Lancez un conteneur avec docker run ou docker compose up : il apparaîtra ici."
                    )
                    .frame(height: 360)
                }
                ForEach(desk.stacks, id: \.project) { stack in
                    StackSection(project: stack.project, containers: stack.containers)
                }
                if desk.hiddenKubernetesCount > 0 {
                    Toggle(
                        "Afficher les \(desk.hiddenKubernetesCount) conteneurs gérés par Kubernetes",
                        isOn: Binding(get: { desk.showKubernetesContainers }, set: { desk.showKubernetesContainers = $0 })
                    )
                    .toggleStyle(.checkbox)
                    .font(Kami.font(12))
                    .foregroundStyle(Kami.inkSoft)
                    .padding(.leading, 6)
                }
            }
            .padding(22)
        }
    }
}

private struct StackSection: View {
    @Environment(EngineDesk.self) private var desk
    @Environment(FoldingTable.self) private var table
    let project: String?
    let containers: [Container]
    @State private var tracing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let project {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project).font(Kami.font(15, .bold))
                        Text(summary)
                            .font(Kami.font(11.5))
                            .foregroundStyle(Kami.inkSoft)
                    }
                    Spacer()
                    if containers.contains(where: \.isRunning) {
                        Button("Tout arrêter") { Task { await desk.stopStack(containers) } }
                            .buttonStyle(PaperButtonStyle())
                    } else {
                        Button("Tout démarrer") { Task { await desk.startStack(containers) } }
                            .buttonStyle(PaperButtonStyle())
                    }
                    Button {
                        Task { await version(project) }
                    } label: {
                        Label(tracing ? "Relevé…" : "Versionner", systemImage: "arrow.triangle.branch")
                    }
                    .buttonStyle(PaperButtonStyle())
                    .disabled(tracing)
                    .help("Crée un projet Origami à partir de la configuration en marche (les mots de passe deviennent des références de secret)")
                }
                .padding(.bottom, 6)
            } else {
                Text("Conteneurs isolés")
                    .font(Kami.font(15, .bold))
                    .padding(.bottom, 6)
            }
            VStack(spacing: 2) {
                ForEach(containers) { container in
                    ContainerRow(container: container)
                }
            }
        }
    }

    private var summary: String {
        let running = containers.filter(\.isRunning).count
        return "\(containers.count) conteneur\(containers.count > 1 ? "s" : ""), \(running) en marche"
    }

    private func version(_ project: String) async {
        tracing = true
        defer { tracing = false }
        guard let tracing = await desk.trace(containers, project: project) else { return }
        table.importStack(tracing.sketch, named: PatternTracer.resourceName(project))
    }
}

private struct ContainerRow: View {
    @Environment(EngineDesk.self) private var desk
    @State private var hovering = false
    let container: Container

    private var isSelected: Bool { desk.selectedContainerID == container.id }

    var body: some View {
        HStack(spacing: 12) {
            StateMark(state: container.state)
            VStack(alignment: .leading, spacing: 3) {
                Text(container.composeService ?? container.name)
                    .font(Kami.font(13.5, isSelected ? .bold : .regular))
                    .lineLimit(1)
                Text(container.image)
                    .font(Kami.mono(11))
                    .foregroundStyle(Kami.inkSoft)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 160, alignment: .leading)
            Spacer(minLength: 8)
            ForEach(container.ports.filter { $0.publicPort != nil }.prefix(2), id: \.self) { port in
                PortChip(port: port)
            }
            Text(container.localizedStatus)
                .font(Kami.font(11.5))
                .foregroundStyle(Kami.inkSoft)
                .lineLimit(1)
                .frame(width: 190, alignment: .trailing)
            ContainerActions(container: container)
                .opacity(hovering || isSelected ? 1 : 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background {
            if isSelected {
                // Sélection Sumi-e : lavis et filet d'or.
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Kami.kin.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Kami.kin.opacity(0.4)))
            } else if hovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Kami.sheet.opacity(0.6))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { desk.selectedContainerID = container.id; Task { await desk.refreshSelection() } }
        .onHover { hovering = $0 }
        .contextMenu {
            if container.isRunning {
                Button("Arrêter") { Task { await desk.stop(container) } }
                Button("Redémarrer") { Task { await desk.restart(container) } }
            } else {
                Button("Démarrer") { Task { await desk.start(container) } }
            }
            Divider()
            Button("Copier l'identifiant") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(container.id, forType: .string)
            }
            Button("Supprimer", role: .destructive) { Task { await desk.remove(container) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(container.name), \(container.localizedStatus)")
    }
}

/// État d'un conteneur en papier : plié (en marche), à plat (arrêté), corné (en pause).
struct StateMark: View {
    let state: Container.State

    static func paper(for state: Container.State) -> Kami.Paper {
        switch state {
        case .running: Kami.paper(1)
        case .paused, .restarting, .created: Kami.paper(2)
        case .exited, .removing: Kami.nezumi
        case .dead: Kami.paper(6)
        }
    }

    var body: some View {
        Group {
            if state == .running {
                FoldedSquare(paper: Self.paper(for: state), size: 13)
            } else {
                Rectangle()
                    .strokeBorder(Self.paper(for: state).face, lineWidth: 1.5)
                    .frame(width: 13, height: 13)
            }
        }
        .help(label)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .running: "En marche"
        case .paused: "En pause"
        case .restarting: "Redémarrage"
        case .created: "Créé"
        case .exited: "Arrêté"
        case .removing: "Suppression"
        case .dead: "En échec"
        }
    }
}

/// Port publié : ouvre le service dans le navigateur.
struct PortChip: View {
    let port: OrigamiEngine.PublishedPort

    var body: some View {
        Button {
            if let url = port.localURL { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: ":\(port.publicPort ?? port.privatePort)")
                    .font(Kami.mono(11.5))
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(Kami.kin)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Kami.kin.opacity(0.45)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(port.localURL == nil)
        .help("Ouvrir http://localhost:\(port.publicPort ?? port.privatePort) (port \(port.privatePort)/\(port.proto) du conteneur)")
    }
}

struct ContainerActions: View {
    @Environment(EngineDesk.self) private var desk
    let container: Container

    var body: some View {
        HStack(spacing: 0) {
            if desk.busy.contains(container.id) {
                ProgressView().controlSize(.small).frame(width: 32)
            } else if container.isRunning {
                Button { Task { await desk.stop(container) } } label: { Label("Arrêter", systemImage: "stop.fill") }
                    .help("Arrêter")
                Button { Task { await desk.restart(container) } } label: { Label("Redémarrer", systemImage: "arrow.clockwise") }
                    .help("Redémarrer")
            } else {
                Button { Task { await desk.start(container) } } label: { Label("Démarrer", systemImage: "play.fill") }
                    .help("Démarrer")
            }
            Button { Task { await desk.remove(container) } } label: { Label("Supprimer", systemImage: "trash") }
                .help("Supprimer le conteneur")
        }
        .buttonStyle(ToolButtonStyle())
    }
}

/// Feuille de détail d'un conteneur : journal, ressources, inspection.
struct ContainerDetail: View {
    @Environment(EngineDesk.self) private var desk
    let container: Container

    enum Tab: String, CaseIterable {
        case logs = "Journal"
        case resources = "Ressources"
        case inspect = "Inspection"
    }

    @State private var tab: Tab = .logs

    var body: some View {
        let paper = StateMark.paper(for: container.state)
        VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        StateMark(state: container.state)
                        Text(container.localizedStatus).font(Kami.font(11.5, .bold)).foregroundStyle(paper.face)
                    }
                    Text(container.composeService ?? container.name)
                        .font(Kami.mincho(22, bold: true))
                        .textSelection(.enabled)
                    HStack(spacing: 12) {
                        Text(container.image).font(Kami.mono(11.5))
                        Text(container.shortID).font(Kami.mono(11.5)).foregroundStyle(Kami.inkFaint)
                    }
                    .foregroundStyle(Kami.inkSoft)
                    HStack(spacing: 8) {
                        ForEach(container.ports.filter { $0.publicPort != nil }, id: \.self) { PortChip(port: $0) }
                        Spacer()
                        ContainerActions(container: container)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.trailing, 20)
                KamiTabs(selection: $tab, paper: Kami.kinPaper)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                CreaseRule(axis: .horizontal)
                switch tab {
                case .logs:
                    // Journal sur l'encre la plus profonde, comme un terminal.
                    LogsView(lines: desk.logs)
                        .background(Kami.sidebar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(16)
                case .resources: ResourcesView(stats: desk.stats, running: container.isRunning)
                case .inspect: InspectionView(inspection: desk.inspection)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Kami.sheet)
    }
}

/// Onglets soulignés d'un pli de la couleur donnée.
struct KamiTabs<Tab: Hashable & RawRepresentable & CaseIterable>: View where Tab.RawValue == String, Tab.AllCases: RandomAccessCollection {
    @Binding var selection: Tab
    let paper: Kami.Paper

    var body: some View {
        HStack(spacing: 22) {
            ForEach(Array(Tab.allCases), id: \.self) { item in
                Button { selection = item } label: {
                    Text(item.rawValue)
                        .font(Kami.font(13, selection == item ? .bold : .regular))
                        .foregroundStyle(selection == item ? Kami.ink : Kami.inkSoft)
                        .padding(.bottom, 9)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(selection == item ? paper.face : .clear).frame(height: 2.5)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item ? .isSelected : [])
            }
        }
    }
}

private struct LogsView: View {
    let lines: [LogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if lines.isEmpty {
                        Text("Aucune ligne de journal pour l'instant.")
                            .font(Kami.font(12.5))
                            .foregroundStyle(Kami.inkSoft)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(Kami.mono(11.5))
                            .foregroundStyle(line.stream == .stderr ? Kami.removed : Kami.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(20)
            }
            .onChange(of: lines.count) { _, count in
                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
    }
}

private struct ResourcesView: View {
    let stats: ContainerStats?
    let running: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !running {
                    Text("Le conteneur est arrêté : aucune consommation.")
                        .foregroundStyle(Kami.inkSoft)
                } else if let stats {
                    Measure(label: "Processeur", value: String(format: "%.1f %%", stats.cpuPercent), detail: "d'un cœur = 100 %")
                    Measure(
                        label: "Mémoire",
                        value: stats.memoryUsage.byteSize,
                        detail: stats.memoryLimit > 0 ? "sur \(stats.memoryLimit.byteSize) disponibles" : nil
                    )
                    Measure(label: "Réseau", value: "↓ \(stats.networkReceived.byteSize)   ↑ \(stats.networkSent.byteSize)", detail: "depuis le démarrage")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Measure: View {
    let label: String
    let value: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Kami.font(12, .bold)).foregroundStyle(Kami.inkSoft)
            Text(value).font(Kami.font(22, .bold)).monospacedDigit()
            if let detail { Text(detail).font(Kami.font(11.5)).foregroundStyle(Kami.inkFaint) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct InspectionView: View {
    let inspection: JSONValue?

    var body: some View {
        ScrollView {
            if let inspection {
                let config = inspection.objectValue?["Config"]?.objectValue ?? [:]
                let env = (config["Env"]?.arrayValue ?? []).compactMap(\.stringValue)
                let mounts = (inspection.objectValue?["Mounts"]?.arrayValue ?? []).compactMap(\.objectValue)
                let labels = (config["Labels"]?.objectValue ?? [:]).sorted { $0.key < $1.key }
                VStack(alignment: .leading, spacing: 22) {
                    Group {
                        Section(title: "Variables d'environnement") {
                            ForEach(env, id: \.self) { entry in
                                let (key, value) = Self.split(entry)
                                Pair(key: key, value: PatternTracer.isSensitive(key, value: value) ? "••••••" : value)
                            }
                        }
                        Section(title: "Montages") {
                            ForEach(mounts.indices, id: \.self) { index in
                                let mount = mounts[index]
                                Pair(
                                    key: mount["Destination"]?.stringValue ?? "?",
                                    value: "\(mount["Type"]?.stringValue ?? "") \(mount["Name"]?.stringValue ?? mount["Source"]?.stringValue ?? "")"
                                )
                            }
                        }
                        Section(title: "Étiquettes") {
                            ForEach(labels, id: \.key) { key, value in Pair(key: key, value: value.displayText) }
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgressView().controlSize(.small).padding(24)
            }
        }
    }

    /// « CLÉ=valeur » ; une entrée sans « = » est une clé sans valeur.
    static func split(_ entry: String) -> (String, String) {
        guard let equals = entry.firstIndex(of: "=") else { return (entry, "") }
        return (String(entry[..<equals]), String(entry[entry.index(after: equals)...]))
    }

    private struct Section<Content: View>: View {
        let title: String
        @ViewBuilder var content: Content

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Kami.font(12, .bold)).foregroundStyle(Kami.inkSoft)
                content
            }
        }
    }

    private struct Pair: View {
        let key: String
        let value: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(key).font(Kami.mono(11.5)).foregroundStyle(Kami.inkSoft).frame(width: 170, alignment: .leading).lineLimit(1)
                Text(value).font(Kami.mono(11.5)).textSelection(.enabled).lineLimit(2)
            }
        }
    }
}
