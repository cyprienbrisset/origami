import AppKit
import OrigamiVirtualization
import SwiftUI

/// Réglages (⌘,) : la machine virtuelle, le pliage profond et les dossiers du Mac partagés avec elle.
/// Écrits dans `~/.origami/engine.json`, appliqués au prochain démarrage du moteur.
struct SettingsView: View {
    @Environment(EngineDesk.self) private var desk
    @Environment(EngineController.self) private var controller

    enum Pane: String, CaseIterable, Identifiable {
        case general = "Général"
        case machine = "Machine"
        case folding = "Pliage profond"
        case shares = "Dossiers partagés"
        case docker = "Docker"
        case kubernetes = "Kubernetes"
        case storage = "Stockage"
        case gains = "Gains"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .machine: "cpu"
            case .folding: "square.stack.3d.down.right"
            case .shares: "folder"
            case .docker: "shippingbox"
            case .kubernetes: "helm"
            case .storage: "internaldrive"
            case .gains: "chart.bar.xaxis"
            }
        }
    }

    @State private var pane: Pane

    init(initialPane: Pane? = nil) {
        let requested = ProcessInfo.processInfo.environment["ORIGAMI_SETTINGS_PANE"].flatMap(Pane.init(rawValue:))
        _pane = State(initialValue: initialPane ?? requested ?? .general)
    }
    @State private var settings = EngineSettings.load()
    @State private var saved = EngineSettings.load()
    @State private var message: (text: String, isError: Bool)?
    @AppStorage(Notifier.enabledKey) private var notifications = true
    @AppStorage(TrafficWatch.enabledKey) private var liveTraffic = true
    @AppStorage(Appearance.key) private var appearance: Appearance = .dark

    private var running: Bool {
        if case .connected = desk.connection { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Pane.allCases) { item in
                    Button {
                        pane = item
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol).font(.system(size: 17))
                            Text(item.rawValue).font(Kami.font(11.5, pane == item ? .bold : .regular))
                        }
                        .frame(width: 88, height: 52)
                        .foregroundStyle(pane == item ? Kami.kin : Kami.inkSoft)
                        .background(RoundedRectangle(cornerRadius: 8).fill(pane == item ? Kami.kin.opacity(0.10) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch pane {
                    case .general: general
                    case .machine: machine
                    case .folding: folding
                    case .shares: SharesEditor(shares: $settings.shares)
                    case .docker: DockerPane()
                    case .kubernetes: KubernetesPane(enabled: $settings.kubernetes, saved: saved.kubernetes)
                    case .storage: StoragePane()
                    case .gains: GainsPane()
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Stockage agit tout de suite : rien à enregistrer.
            if pane != .storage && pane != .gains {
                Divider()
                footer
            }
        }
        .frame(width: 680, height: 560)
        .background(Kami.board)
        .onChange(of: appearance) { Appearance.apply(appearance) }
    }

    // MARK: Général

    @ViewBuilder
    private var general: some View {
        Text("Préférences de l'app, appliquées tout de suite (elles ne touchent pas au moteur).")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
        Setting("Apparence", value: appearance.title) {
            Picker("", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
        Check("Appels en direct dans le schéma", isOn: $liveTraffic,
              help: "Relever toutes les 2 s les connexions entre services et les animer dans le schéma. Sur un grand projet, le couper allège nettement l'app.")
        Check("Notifications", isOn: $notifications,
              help: "Un service qui se met à échouer (redémarre en boucle, sort en erreur, devient malade) ou une branche endormie par le moteur : une notification macOS.")
    }

    // MARK: Machine

    @ViewBuilder
    private var machine: some View {
        Setting("Processeurs", value: "\(settings.cpus) sur \(EngineSettings.hostCores)") {
            Slider(value: Binding(get: { Double(settings.cpus) }, set: { settings.cpus = Int($0) }),
                   in: 1...Double(EngineSettings.hostCores), step: 1)
        }
        Setting("Mémoire de la VM", value: gib(settings.memoryMiB),
                help: "Plafond de la mémoire que la VM peut prendre au Mac : elle la garde une fois touchée.") {
            Slider(value: Binding(get: { Double(settings.memoryMiB) }, set: { settings.memoryMiB = UInt64($0) / 512 * 512 }),
                   in: 2048...Double(max(2048, EngineSettings.hostMemoryMiB * 3 / 4)), step: 512)
        }
        Setting("Swap compressé (zram)", value: settings.zramPercent == 0 ? "désactivé" : "\(settings.zramPercent) % de la mémoire",
                help: "Reçoit la mémoire des branches endormies, compressée en RAM (zstd).") {
            Slider(value: Binding(get: { Double(settings.zramPercent) }, set: { settings.zramPercent = Int($0) }), in: 0...100, step: 5)
        }
        Setting("Cache de fichiers", value: settings.pageCacheMiB == 0 ? "sans plafond" : gib(UInt64(settings.pageCacheMiB)),
                help: "Fichiers lus ou écrits gardés en mémoire par la VM (images, bases). Au-delà, le cache est libéré : l'empreinte de la VM sur le Mac ne monte plus jusqu'à sa taille. Plus haut : bases plus rapides, plus de mémoire prise au Mac.") {
            Slider(value: Binding(get: { Double(settings.pageCacheMiB) }, set: { settings.pageCacheMiB = Int($0) / 256 * 256 }),
                   in: 0...Double(max(1024, settings.memoryMiB / 2)), step: 256)
        }
        Setting("Disque des images et conteneurs", value: "\(settings.dataDiskGiB) Gio",
                help: "Fichier creux : n'occupe sur le Mac que ce qui est écrit. Ne peut que grandir.") {
            Stepper("", value: Binding(get: { Int(settings.dataDiskGiB) }, set: { settings.dataDiskGiB = UInt64(max($0, Int(saved.dataDiskGiB))) }),
                    in: Int(saved.dataDiskGiB)...2048, step: 16).labelsHidden()
        }
        Setting("Disque des volumes (btrfs)", value: "\(settings.volumesDiskGiB) Gio",
                help: "Volumes copie-à-l'écriture et instantanés de données. Ne peut que grandir.") {
            Stepper("", value: Binding(get: { Int(settings.volumesDiskGiB) }, set: { settings.volumesDiskGiB = UInt64(max($0, Int(saved.volumesDiskGiB))) }),
                    in: Int(saved.volumesDiskGiB)...2048, step: 16).labelsHidden()
        }
        Setting("Écritures disque", value: syncTitle(settings.diskSynchronization),
                help: "Ce que coûte un fsync des bases dans la VM. Rapide (défaut) : les données survivent à un plantage de la VM ou de l'app, pas forcément à une coupure de courant du Mac (≈ 2 500 fsync/s mesurés). Sûr : survivent à tout, ≈ 50 fsync/s, 2 à 3 fois plus lent au démarrage d'une base.") {
            Picker("", selection: $settings.diskSynchronization) {
                ForEach(WorkshopConfiguration.DiskSynchronization.allCases, id: \.self) { Text(syncTitle($0)).tag($0) }
            }
            .labelsHidden()
            .frame(width: 240)
        }
        Check("Mémoire dense", isOn: $settings.denseMemory,
              help: "Les conteneurs semblables partagent leur mémoire de démarrage. Désactive l'ASLR et l'aléa de hachage dans les conteneurs : adapté au développement local.")
    }

    // MARK: Pliage profond

    @ViewBuilder
    private var folding: some View {
        Text("Le moteur endort les branches inactives, donne la priorité CPU à la branche active et ajuste la mémoire de celles en arrière-plan.")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        Setting("Endormir une branche inactive après",
                value: settings.deepFolding.hibernateAfterMinutes == 0 ? "jamais" : "\(settings.deepFolding.hibernateAfterMinutes) min",
                help: "Gel des conteneurs propres, mémoire poussée vers zram ; une connexion sur un port publié la réveille.") {
            Picker("", selection: $settings.deepFolding.hibernateAfterMinutes) {
                Text("Jamais").tag(0)
                ForEach([5, 10, 15, 30, 60, 120, 480], id: \.self) { Text("\($0) min").tag($0) }
            }
            .labelsHidden()
            .frame(width: 140)
        }
        Setting("Mettre l'atelier en sommeil après",
                value: settings.deepFolding.sleepWorkshopAfterMinutes == 0 ? "jamais" : "\(settings.deepFolding.sleepWorkshopAfterMinutes) min",
                help: "Quand toutes les branches dorment et que rien n'arrive du Mac, la VM entière se met en pause : plus aucun processeur occupé. La première connexion (docker, app, port publié) la réveille. Jamais avec Kubernetes.") {
            Picker("", selection: $settings.deepFolding.sleepWorkshopAfterMinutes) {
                Text("Jamais").tag(0)
                ForEach([2, 5, 10, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
            }
            .labelsHidden()
            .frame(width: 140)
        }
        Check("Ballon mémoire", isOn: $settings.deepFolding.memoryBalloon,
              help: "L'invité cède sa mémoire libre au-delà d'une réserve. Mesuré sur Mac Intel : l'empreinte macOS de la VM ne baisse pas pour autant ; pour borner la mémoire prise au Mac, réglez plutôt la mémoire de la VM.")
        if settings.deepFolding.memoryBalloon {
            Setting("Réserve gardée dans la VM", value: "\(settings.deepFolding.balloonReserveMiB) Mio") {
                Slider(value: Binding(get: { Double(settings.deepFolding.balloonReserveMiB) },
                                      set: { settings.deepFolding.balloonReserveMiB = Int($0) / 128 * 128 }),
                       in: 256...4096, step: 128)
            }
        }
        Check("Mémoire juste suffisante", isOn: $settings.deepFolding.justEnoughMemory,
              help: "Abaisse le plafond mémoire (memory.high) des branches de fond tant que la pression mémoire reste faible.")
        Check("Fusion guidée des pages identiques (KSM)", isOn: $settings.deepFolding.guidedKSM,
              help: "Balaye plus vite après le démarrage d'une branche, ralentit quand le rendement baisse.")
        Setting("Priorité CPU", value: "active \(settings.deepFolding.activeCPUWeight) · fond \(settings.deepFolding.backgroundCPUWeight)",
                help: "Poids cgroup (cpu.weight) : la branche active passe avant les autres quand le CPU est disputé.") {
            Picker("", selection: Binding(get: { settings.deepFolding.backgroundCPUWeight },
                                          set: { settings.deepFolding.backgroundCPUWeight = $0 })) {
                Text("Fond très discret (50)").tag(50)
                Text("Fond discret (100)").tag(100)
                Text("Fond modéré (300)").tag(300)
                Text("Égalité (1000)").tag(1000)
            }
            .labelsHidden()
            .frame(width: 200)
        }
    }

    // MARK: Pied

    private var footer: some View {
        HStack(spacing: 10) {
            if let message {
                Text(message.text)
                    .font(Kami.font(12))
                    .foregroundStyle(message.isError ? Kami.removed : Kami.inkSoft)
                    .lineLimit(2)
            } else if settings != saved {
                Text(running ? "Modifié : appliqué au prochain démarrage du moteur." : "Modifié.")
                    .font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
            }
            Spacer()
            Button("Rétablir") {
                settings = saved
                message = nil
            }
            .disabled(settings == saved)
            if running {
                Button("Enregistrer et redémarrer") {
                    guard save() else { return }
                    Task {
                        await controller.stop()
                        await controller.start { await desk.connectIfAvailable() }
                    }
                }
                .disabled(settings == saved || controller.isBusy)
                .help("Arrête le moteur (les conteneurs s'arrêtent) puis le relance avec ces réglages.")
            }
            Button("Enregistrer") { _ = save() }
                .keyboardShortcut(.defaultAction)
                .disabled(settings == saved)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func save() -> Bool {
        do {
            try settings.validate()
            try EngineSettings.save(settings)
            saved = settings
            message = (running ? "Enregistré. Redémarrez le moteur pour appliquer." : "Enregistré.", false)
            return true
        } catch {
            message = (error.localizedDescription, true)
            return false
        }
    }

    private func syncTitle(_ mode: WorkshopConfiguration.DiskSynchronization) -> String {
        switch mode {
        case .fsync: "Rapide (fsync)"
        case .full: "Sûr (synchronisation complète)"
        case .none: "Sans synchronisation (jetable)"
        }
    }

    private func gib(_ mib: UInt64) -> String {
        "\((Double(mib) / 1024).formatted(.number.precision(.fractionLength(1)))) Gio sur \(EngineSettings.hostMemoryMiB / 1024) Gio"
    }
}

/// Ligne de réglage : libellé, valeur courante, contrôle, explication.
private struct Setting<Control: View>: View {
    let title: String
    let value: String
    var help: String?
    @ViewBuilder let control: Control

    init(_ title: String, value: String, help: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.value = value
        self.help = help
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Kami.font(13, .bold))
                Spacer()
                Text(verbatim: value).font(Kami.font(12)).foregroundStyle(Kami.kin).monospacedDigit()
            }
            control.frame(maxWidth: 420, alignment: .leading)
            if let help {
                Text(help).font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct Check: View {
    let title: String
    @Binding var isOn: Bool
    let help: String

    init(_ title: String, isOn: Binding<Bool>, help: String) {
        self.title = title
        self._isOn = isOn
        self.help = help
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(title, isOn: $isOn).toggleStyle(.checkbox).font(Kami.font(13, .bold))
            Text(help).font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft)
                .fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
        }
    }
}

/// Dossiers du Mac visibles dans la VM (virtiofs). Un montage de dossier (`bind`) hors de ces dossiers
/// est refusé au démarrage d'une branche : Docker y créerait un dossier vide.
private struct SharesEditor: View {
    @Binding var shares: [WorkshopConfiguration.Share]

    var body: some View {
        Text("Les services qui montent un fichier ou un dossier du Mac (configuration, code en direct) ne voient que ces dossiers. Un projet ailleurs doit être déplacé ou son dossier ajouté ici.")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 0) {
            ForEach($shares, id: \.tag) { $share in
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(Kami.kin)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: share.path).font(Kami.font(12.5, .semibold)).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: "étiquette \(share.tag)").font(Kami.font(11)).foregroundStyle(Kami.inkFaint)
                    }
                    Spacer()
                    Toggle("Lecture seule", isOn: $share.readOnly).toggleStyle(.checkbox).font(Kami.font(12))
                    Button {
                        shares.removeAll { $0.tag == share.tag }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Kami.inkSoft)
                    .help("Ne plus partager ce dossier")
                    .disabled(shares.count == 1)
                }
                .padding(.vertical, 9).padding(.horizontal, 12)
                Divider()
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Kami.crease))
        Button("Ajouter un dossier…") { add() }
            .buttonStyle(PaperButtonStyle())
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Partager"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.resolvingSymlinksInPath().path
        // Déjà couvert par un dossier partagé : rien à ajouter.
        guard !shares.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { return }
        var tag = "dossier\(shares.count)"
        while shares.contains(where: { $0.tag == tag }) { tag += "x" }
        shares.append(.init(tag: tag, path: path))
    }
}

/// Le CLI `docker` du Mac pointé vers le moteur Origami (contexte `origami`).
private struct DockerPane: View {
    @State private var current = DockerContext.current()
    @State private var error: String?

    var body: some View {
        Text("Avec le contexte « origami », les commandes docker et docker compose du Mac parlent au moteur Origami.")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
            Text("Contexte actuel").font(Kami.font(13, .bold))
            Text(verbatim: current ?? (DockerContext.executable == nil ? "docker absent" : "inconnu"))
                .font(Kami.mono(12)).foregroundStyle(current == DockerContext.name ? Kami.kin : Kami.inkSoft)
        }
        if current != DockerContext.name {
            Button("Utiliser Origami pour docker") {
                error = DockerContext.configure()
                current = DockerContext.current()
            }
            .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
            .disabled(DockerContext.executable == nil)
        }
        if let error { Text(error).font(Kami.font(12)).foregroundStyle(Kami.removed) }
        Text("Équivalent en ligne de commande :").font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
        Text(verbatim: DockerContext.commands)
            .font(Kami.mono(11.5))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Kami.sheetBack.opacity(0.4)))
    }
}
