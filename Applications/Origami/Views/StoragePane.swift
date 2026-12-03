import OrigamiEngine
import OrigamiPress
import SwiftUI

/// Réglages › Stockage : ce qui prend de la place dans le moteur, et de quoi la libérer.
/// Rien de ce qui tourne n'est touché, ni les données des branches (`ScrapBin`).
struct StoragePane: View {
    @Environment(EngineDesk.self) private var desk
    @State private var survey: ScrapBin.Survey?
    @State private var working: String?
    @State private var message: (text: String, isError: Bool)?
    @State private var confirmAll = false

    private var running: Bool {
        if case .connected = desk.connection { return true }
        return false
    }

    private var bin: ScrapBin {
        ScrapBin(engine: DockerEngine(socketPath: EngineLocator.socketPath), desk: SocketWorkshopDesk.standard())
    }

    var body: some View {
        Text("Images, cache de construction et disques de la VM grossissent avec le temps. Rien de ce qui tourne n'est touché, ni les données des branches (volumes nommés, instantanés).")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        if !running {
            Text("Démarrez le moteur pour voir la place occupée.").font(Kami.font(12.5)).foregroundStyle(Kami.inkSoft)
        } else if let survey {
            VStack(spacing: 0) {
                row(.buildCache, "Cache de construction", "\(size(survey.engine.buildCache)) au total. Les prochaines constructions repartent de zéro.", survey)
                row(.images, "Images inutilisées", "\(survey.engine.unusedImageCount) image(s) qu'aucun conteneur n'utilise, retéléchargées ou reconstruites au besoin.", survey)
                row(.origami, "Données orphelines d'Origami", "\(survey.orphanSubvolumes) sous-volume(s) qu'aucun volume ne référence, \(survey.orphanNetworks) réseau(x) sans conteneur.", survey)
                row(.containers, "Conteneurs arrêtés", "\(survey.engine.stoppedContainerCount) conteneur(s) hors Origami (ceux d'Origami sont recréés au démarrage d'une branche).", survey)
                row(.volumes, "Volumes anonymes", "\(survey.engine.unusedAnonymousVolumeCount) volume(s) sans nom ni conteneur. Les volumes nommés ne sont jamais touchés.", survey)
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Kami.crease))
            HStack(spacing: 10) {
                Button("Tout libérer (\(size(survey.totalReclaimable)))") { confirmAll = true }
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                    .disabled(working != nil || survey.totalReclaimable == 0)
                Button { Task { await refresh() } } label: { Label("Actualiser", systemImage: "arrow.clockwise") }
                    .buttonStyle(PaperButtonStyle())
                    .disabled(working != nil)
                if working != nil { ProgressView().controlSize(.small) }
            }
            compactSection(survey)
        } else {
            ProgressView("Mesure de la place (jusqu'à une minute)…").font(Kami.font(12))
        }
        if let message {
            Text(message.text).font(Kami.font(12)).foregroundStyle(message.isError ? Kami.removed : Kami.added)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("En ligne de commande : origami prune --dry-run, puis origami prune --all.")
            .font(Kami.mono(11)).foregroundStyle(Kami.inkFaint).textSelection(.enabled)
            .confirmationDialog("Tout libérer ?", isPresented: $confirmAll) {
                Button("Tout libérer") { Task { await sweep(Set(ScrapBin.Scrap.allCases), label: "Tout") } }
            } message: {
                Text("Cache de construction, images inutilisées, données orphelines, conteneurs arrêtés hors Origami et volumes anonymes. Les prochaines constructions et téléchargements seront plus longs.")
            }
            .task(id: running) { if running { await refresh() } }
    }

    private func row(_ scrap: ScrapBin.Scrap, _ title: String, _ detail: String, _ survey: ScrapBin.Survey) -> some View {
        let bytes = survey.reclaimable(scrap)
        // Des éléments vides (volumes anonymes sans contenu) encombrent sans prendre de place : à retirer aussi.
        let count = switch scrap {
        case .buildCache, .images: bytes > 0 ? 1 : 0
        case .containers: survey.engine.stoppedContainerCount
        case .volumes: survey.engine.unusedAnonymousVolumeCount
        case .origami: survey.orphanSubvolumes + survey.orphanNetworks
        }
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Kami.font(13, .bold))
                    Text(detail).font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(verbatim: bytes > 0 ? size(bytes) : "—").font(Kami.font(12)).foregroundStyle(bytes > 0 ? Kami.kin : Kami.inkFaint).monospacedDigit()
                Button("Libérer") { Task { await sweep([scrap], label: title) } }
                    .buttonStyle(PaperButtonStyle())
                    .disabled(working != nil || count == 0)
                    .accessibilityLabel("Libérer : \(title)")
            }
            .padding(.vertical, 9).padding(.horizontal, 12)
            Divider()
        }
    }

    @ViewBuilder
    private func compactSection(_ survey: ScrapBin.Survey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Disques de la VM sur le Mac").font(Kami.font(13, .bold))
            ForEach(survey.files, id: \.path) { file in
                let used = survey.disks[file.path.hasSuffix("volumes.img") ? "volumes" : "data"]
                Text(verbatim: "\(file.name) : \(size(file.allocated)) pris sur le Mac"
                     + (used.map { ", \(size($0.size - $0.free)) utilisés dans la VM" } ?? ""))
                    .font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
            }
            Text("Un disque de la VM ne rend jamais seul la place libérée : « Rendre la place au Mac » la signale au Mac (TRIM), sans rien supprimer.")
                .font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
            Button("Rendre la place au Mac") { Task { await compact() } }
                .buttonStyle(PaperButtonStyle())
                .disabled(working != nil || survey.disks.isEmpty)
            if survey.disks.isEmpty {
                Text("Redémarrez le moteur pour en profiter (système invité plus ancien).")
                    .font(Kami.font(11.5)).foregroundStyle(Kami.inkFaint)
            }
        }
        .padding(.top, 6)
    }

    private func refresh() async {
        do {
            survey = try await bin.survey()
        } catch {
            message = ("Place illisible : \(error.localizedDescription)", true)
        }
    }

    private func sweep(_ scraps: Set<ScrapBin.Scrap>, label: String) async {
        working = label
        defer { working = nil }
        do {
            let reclaimed = try await bin.sweep(scraps)
            message = ("\(size(reclaimed)) libérés dans la VM.", false)
        } catch {
            message = ("Nettoyage interrompu : \(error.localizedDescription)", true)
        }
        await refresh()
        await desk.refreshAll()
    }

    private func compact() async {
        working = "compact"
        defer { working = nil }
        do {
            let returned = try await bin.compact()
            message = (returned > 0 ? "\(size(returned)) rendus au Mac." : "Rien à rendre au Mac pour l'instant.", false)
        } catch {
            message = ("Compactage impossible : \(error.localizedDescription)", true)
        }
        await refresh()
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
