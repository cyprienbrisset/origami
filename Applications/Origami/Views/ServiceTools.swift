import AppKit
import OrigamiEngine
import SwiftUI

/// Outils d'un service en marche, dans le panneau du schéma : terminal dans le conteneur, journaux en direct.
struct ServiceTools: View {
    @Environment(EngineDesk.self) private var desk
    let container: Container

    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if container.vitality.isFailing {
                Label(container.vitality.label + " — voir les journaux ci-dessous", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Kami.removed)
            }
            HStack(spacing: 8) {
                if working {
                    ProgressView().controlSize(.small)
                } else if container.isRunning || container.state == .restarting {
                    Button("Redémarrer") { act { try await $0.restart(container: container.id) } }
                        .buttonStyle(PaperButtonStyle())
                        .fixedSize()
                    Button("Arrêter") { act { try await $0.stop(container: container.id) } }
                        .buttonStyle(PaperButtonStyle())
                        .fixedSize()
                } else if container.state != .paused {
                    Button("Démarrer") { act { try await $0.start(container: container.id) } }
                        .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
                        .fixedSize()
                }
            }
            .help("Agit sur ce seul conteneur ; « Démarrer la branche » recrée tout ce qui manque.")
            HStack(spacing: 8) {
                Button {
                    error = ContainerTerminal.open(container.name)
                } label: {
                    Label("Ouvrir un terminal", systemImage: "terminal")
                }
                .buttonStyle(PaperButtonStyle())
                .fixedSize()
                .help("Ouvre Terminal avec un shell dans le conteneur (bash s'il existe, sinon sh).")
                .disabled(!container.isRunning)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ContainerTerminal.command(container.name), forType: .string)
                } label: {
                    Label("Copier la commande", systemImage: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(Kami.inkSoft)
            }
            if let error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Kami.removed)
            }
        }
    }
}

extension ServiceTools {
    private func act(_ action: @escaping (any ContainerEngine) async throws -> Void) {
        guard let engine = desk.engine else { return }
        working = true
        Task {
            do { try await action(engine) } catch { self.error = error.localizedDescription }
            await desk.refreshContainers()
            working = false
        }
    }
}

/// Shell interactif dans un conteneur du moteur Origami, ouvert dans Terminal.
enum ContainerTerminal {
    /// Commande `docker exec` vers le moteur Origami (sans dépendre du contexte docker actif).
    static func command(_ name: String) -> String {
        let docker = DockerContext.executable?.path ?? "docker"
        let safe = name.filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        return "DOCKER_HOST=\(DockerContext.socketURI) \(docker) exec -it \(safe) sh -c 'command -v bash >/dev/null && exec bash || exec sh'"
    }

    /// Ouvre une fenêtre de Terminal sur le conteneur. Retourne un message d'erreur éventuel.
    @MainActor
    static func open(_ name: String) -> String? {
        guard DockerContext.executable != nil else { return "Le CLI docker n'est pas installé sur ce Mac." }
        let script = """
        tell application "Terminal"
            activate
            do script "\(command(name).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))"
        end tell
        """
        var failure: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&failure)
        guard let failure else { return nil }
        return "Ouverture de Terminal impossible : \(failure[NSAppleScript.errorMessage] as? String ?? "autorisation refusée") (Réglages Système › Confidentialité › Automatisation)."
    }
}

/// Journaux d'un conteneur, rafraîchis toutes les 2 s tant que le panneau est affiché.
struct ServiceLogs: View {
    @Environment(EngineDesk.self) private var desk
    let container: Container
    /// Hauteur de la zone des lignes (nil : toute la place disponible, dans la fenêtre des journaux).
    var height: CGFloat? = 220
    /// Dernières lignes relues.
    var tail: Int = 300
    @State private var expanded = false

    @State private var lines: [LogLine] = []
    @State private var filter = ""
    @State private var follow = true

    private var shown: [LogLine] {
        filter.isEmpty ? lines : lines.filter { $0.text.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("", text: $filter, prompt: Text("filtrer"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .frame(maxWidth: 180)
                Toggle("Suivre", isOn: $follow).toggleStyle(.checkbox).font(.system(size: 11.5))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.map(\.text).joined(separator: "\n"), forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Kami.inkSoft)
                .help("Copier les lignes affichées")
                if height != nil {
                    Button { expanded = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Kami.inkSoft)
                        .help("Ouvrir les journaux dans une fenêtre")
                }
            }
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { index, line in
                            Text(verbatim: line.text)
                                .font(Kami.mono(11))
                                .foregroundStyle(line.stream == .stderr ? Kami.removed.opacity(0.9) : Kami.inkSoft)
                                .textSelection(.enabled)
                                .fixedSize()
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .frame(height: height)
                .frame(maxHeight: height == nil ? .infinity : nil)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))
                .onChange(of: lines.count) {
                    if follow, !shown.isEmpty { proxy.scrollTo(shown.count - 1, anchor: .bottom) }
                }
            }
            if lines.isEmpty {
                Text(container.isRunning ? "Aucune ligne pour l'instant." : "Le service est arrêté : dernières lignes de son exécution.")
                    .font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
            }
        }
        .sheet(isPresented: $expanded) { LogsWindow(container: container) }
        .task(id: container.id) {
            while !Task.isCancelled {
                // Mise à jour seulement si le journal a changé : 300 lignes redessinées toutes les
                // 2 s ralentissaient tout le panneau.
                if let engine = desk.engine, let fetched = try? await engine.logs(container: container.id, tail: tail), fetched != lines {
                    lines = fetched
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Journaux d'un conteneur dans une fenêtre : 2 000 dernières lignes, même filtre et même suivi.
struct LogsWindow: View {
    let container: Container
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(container.name).font(Kami.title(18))
                Text(container.isRunning ? "en marche" : "arrêté").font(.system(size: 11.5)).foregroundStyle(Kami.inkFaint)
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ServiceLogs(container: container, height: nil, tail: 2000)
        }
        .padding(18)
        .frame(minWidth: 820, idealWidth: 1100, minHeight: 520, idealHeight: 720)
        .background(Kami.sheet)
    }
}
