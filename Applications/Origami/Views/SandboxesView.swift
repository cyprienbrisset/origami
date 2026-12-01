import OrigamiEngine
import OrigamiPress
import SwiftUI

/// Bacs à sable en marche : copies éphémères d'une branche démarrées par `origami sandbox up` ou
/// par un agent IA (outil MCP `sandbox_create`) pour ses tests e2e. Lecture seule, sauf « Détruire ».
struct SandboxesView: View {
    @Environment(EngineDesk.self) private var desk

    var body: some View {
        let sandboxes = desk.sandboxes
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if sandboxes.isEmpty {
                    EmptyState(
                        title: "Aucun bac à sable",
                        message: "Un bac à sable est une copie isolée d'une branche, sur des ports libres, pour les tests e2e. Les agents IA en créent avec l'outil MCP sandbox_create ; en ligne de commande : origami sandbox up."
                    )
                    .frame(height: 360)
                } else {
                    Text("\(sandboxes.count) bac\(sandboxes.count > 1 ? "s" : "") à sable en marche, isolé\(sandboxes.count > 1 ? "s" : "") de vos branches (volumes et réseau propres).")
                        .font(Kami.font(12))
                        .foregroundStyle(Kami.inkSoft)
                        .padding(.leading, 4)
                    ForEach(sandboxes, id: \.id) { sandbox in
                        SandboxCard(sandbox: sandbox)
                    }
                }
            }
            .padding(22)
        }
    }
}

private struct SandboxCard: View {
    @Environment(EngineDesk.self) private var desk
    let sandbox: SandboxInfo
    @State private var confirming = false

    var body: some View {
        let destroying = desk.busy.contains(sandbox.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                FoldedSquare(paper: Kami.kinPaper, size: 14)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(sandbox.project.isEmpty ? "Projet inconnu" : sandbox.project)
                            .font(Kami.mincho(16, bold: true))
                        Label(sandbox.ref.isEmpty ? "référence inconnue" : sandbox.ref, systemImage: refSymbol)
                            .font(Kami.mono(11.5))
                            .foregroundStyle(Kami.kin)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(facts)
                        .font(Kami.font(11.5))
                        .foregroundStyle(Kami.inkSoft)
                        .lineLimit(1)
                    Text(verbatim: sandbox.id.lowercased())
                        .font(Kami.mono(10.5))
                        .foregroundStyle(Kami.inkFaint)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if destroying { ProgressView().controlSize(.small) }
                Button(destroying ? "Destruction…" : "Détruire", role: .destructive) { confirming = true }
                    .buttonStyle(PaperButtonStyle())
                    .disabled(destroying)
                    .help("Supprime ses conteneurs, son réseau et ses volumes")
            }
            CreaseRule(axis: .horizontal)
            VStack(spacing: 2) {
                ForEach(sandbox.services, id: \.container) { service in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(service.state == "running" ? Kami.added : Kami.nezumi.face)
                            .frame(width: 7, height: 7)
                        Text(service.name).font(Kami.font(13)).lineLimit(1)
                        Text(service.state == "running" ? "en marche" : service.state)
                            .font(Kami.font(11.5))
                            .foregroundStyle(Kami.inkSoft)
                        Spacer(minLength: 8)
                        ForEach(service.urls.sorted { $0.key < $1.key }, id: \.key) { port, url in
                            SandboxPortChip(port: port, url: url)
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .confirmationDialog("Détruire ce bac à sable ?", isPresented: $confirming) {
            Button("Détruire", role: .destructive) { Task { await desk.destroySandbox(sandbox.id) } }
        } message: {
            Text("Ses conteneurs, son réseau et ses volumes sont supprimés. Un agent qui l'utilise encore perdra ses tests en cours.")
        }
    }

    /// Une empreinte hexadécimale est un commit ; sinon une branche (ou un tag).
    private var refSymbol: String {
        let hex = sandbox.ref.count >= 7 && sandbox.ref.allSatisfy(\.isHexDigit)
        return hex ? "smallcircle.filled.circle" : "arrow.triangle.branch"
    }

    /// Auteur, âge et mémoire, sur une ligne.
    private var facts: String {
        var parts: [String] = []
        if let agent = sandbox.agent {
            parts.append(agent.hasPrefix("agent:") ? "créé par l'agent \(agent.dropFirst(6))" : "créé par \(agent)")
        } else {
            parts.append("auteur inconnu")
        }
        if let created = sandbox.createdAt { parts.append(created.formatted(.relative(presentation: .named))) }
        parts.append("\(sandbox.services.count) service\(sandbox.services.count > 1 ? "s" : "")")
        if let memory = desk.memory(ofSandbox: sandbox.id) { parts.append("\(memory.byteSize) de mémoire") }
        return parts.joined(separator: " · ")
    }
}

/// Port publié d'un bac à sable, ouvrable dans le navigateur (localhost seulement).
private struct SandboxPortChip: View {
    let port: String
    let url: String

    var body: some View {
        let target = URL(string: url).flatMap { $0.host == "localhost" || $0.host == "127.0.0.1" ? $0 : nil }
        Button {
            if let target { NSWorkspace.shared.open(target) }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: target?.port.map { ":\($0)" } ?? port)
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
        .disabled(target == nil)
        .help("Ouvrir \(url) (port \(port) du conteneur)")
    }
}
