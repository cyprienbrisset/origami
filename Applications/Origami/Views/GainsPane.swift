import OrigamiEngine
import SwiftUI

/// Réglages › Gains : ce que les mécanismes d'Origami font gagner sur ce Mac, mesuré. Les uns se
/// lisent sur l'état présent (conteneurs partagés entre branches, couches d'images communes, mémoire
/// fusionnée ou compressée), les autres sont cumulés par le moteur (`GainsLedger`).
struct GainsPane: View {
    @Environment(EngineDesk.self) private var desk
    @State private var sharing: ImageSharing?
    @State private var gains = GainsLedger.load()
    @State private var ledger = FlapLedger.current()

    private var running: Bool {
        if case .connected = desk.connection { return true }
        return false
    }

    /// Conteneurs évités : un conteneur qui sert N branches en remplace N.
    private var sharedContainers: (running: Int, without: Int) {
        let origami = desk.containers.filter { $0.labels["dev.origami.sheet"] != nil && ($0.isRunning || $0.state == .paused) }
        let without = origami.reduce(0) { total, container in
            total + max(1, (container.labels["dev.origami.flaps"] ?? "").split(separator: ",").count)
        }
        return (origami.count, without)
    }

    var body: some View {
        Text("Ce que les mécanismes d'Origami font gagner sur ce Mac, mesuré : maintenant pour les branches en marche, et en cumul depuis l'installation.")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        if !running {
            Text("Démarrez le moteur pour voir les gains.").font(Kami.font(12.5)).foregroundStyle(Kami.inkSoft)
        } else {
            VStack(spacing: 0) {
                let containers = sharedContainers
                gain("Services partagés entre branches",
                     value: containers.without > containers.running ? "\(containers.without - containers.running) conteneur(s) évité(s)" : "—",
                     detail: "Un service identique d'une branche à l'autre ne tourne qu'une fois.",
                     without: Double(containers.without), with: Double(containers.running), unit: { "\(Int($0)) conteneurs" })
                if let sharing {
                    gain("Couches d'images communes",
                         value: sharing.saved > 0 ? size(sharing.saved) : "—",
                         detail: "\(sharing.count) image(s). Les branches et les services au même contenu partagent leurs couches (dépendances Node de la branche de référence comprises).",
                         without: Double(sharing.unshared), with: Double(sharing.onDisk), unit: { size(Int64($0)) })
                }
                gain("Fichiers identiques entre images",
                     value: gains.dedupedBytes > 0 ? size(gains.dedupedBytes) : "—",
                     detail: gains.dedupedFiles > 0
                        ? "\(gains.dedupedFiles) fichier(s) ramenés à un seul exemplaire, sur le disque et en mémoire."
                        : "Passage toutes les heures, ou origami prune --dedupe.")
                if let pages = ledger?.ksmSharingPages, pages > 0 {
                    gain("Mémoire fusionnée (KSM)", value: size(pages * 4096),
                         detail: "Pages identiques des conteneurs (runtimes, bibliothèques) fusionnées en une seule.")
                }
                if let zram = ledger?.zram, zram.originalBytes > 0 {
                    gain("Mémoire compressée (branches endormies)", value: size(max(0, zram.originalBytes - zram.memoryUsedBytes)),
                         detail: "Mémoire des branches endormies compressée dans la VM.",
                         without: Double(zram.originalBytes), with: Double(zram.memoryUsedBytes), unit: { size(Int64($0)) })
                }
                gain("Sommeil de l'atelier",
                     value: gains.sleptSeconds > 0 ? duration(gains.sleptSeconds) : "—",
                     detail: gains.slumbers > 0
                        ? "VM en pause \(gains.slumbers) fois, sans aucun processeur occupé, quand plus rien ne tournait."
                        : "La VM se met en pause quand toutes les branches dorment et que rien n'arrive du Mac.")
                gain("Démarrages réordonnés",
                     value: gains.deferredStarts > 0 ? "\(gains.deferredStarts) service(s)" : "—",
                     detail: "Services jamais appelés démarrés après les autres : la branche est utilisable plus tôt.")
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Kami.crease))
            Button { Task { await refresh() } } label: { Label("Actualiser", systemImage: "arrow.clockwise") }
                .buttonStyle(PaperButtonStyle())
        }
        Text("Comparatif avec un autre moteur : cyprienbrisset.github.io/origami/performance")
            .font(Kami.mono(11)).foregroundStyle(Kami.inkFaint).textSelection(.enabled)
            .task(id: running) { if running { await refresh() } }
    }

    /// Une ligne : titre, valeur, explication, et bande « sans Origami / avec Origami » si elle a un sens.
    private func gain(_ title: String, value: String, detail: String,
                      without: Double? = nil, with: Double? = nil, unit: ((Double) -> String)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Kami.font(13, .bold))
                Spacer(minLength: 8)
                Text(verbatim: value).font(Kami.mincho(16, bold: true)).foregroundStyle(value == "—" ? Kami.inkFaint : Kami.kin).monospacedDigit()
            }
            Text(detail).font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
            if let without, let with, let unit, without > 0, with < without {
                GeometryReader { geometry in
                    VStack(alignment: .leading, spacing: 3) {
                        strip(width: geometry.size.width, ratio: 1, filled: false, label: "sans Origami : \(unit(without))")
                        strip(width: geometry.size.width, ratio: with / without, filled: true, label: "avec Origami : \(unit(with))")
                    }
                }
                .frame(height: 34)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func strip(width: CGFloat, ratio: Double, filled: Bool, label: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(filled ? Kami.kin : Color.clear)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(filled ? Color.clear : Kami.inkFaint, lineWidth: 1))
                .frame(width: max(3, (width * 0.62) * ratio), height: 12)
            Text(label).font(Kami.font(10.5)).foregroundStyle(filled ? Kami.ink : Kami.inkSoft).monospacedDigit()
        }
    }

    private func refresh() async {
        gains = GainsLedger.load()
        ledger = FlapLedger.current()
        sharing = try? await DockerEngine(socketPath: EngineLocator.socketPath).imageSharing()
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func duration(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds) ?? "\(Int(seconds)) s"
    }
}
