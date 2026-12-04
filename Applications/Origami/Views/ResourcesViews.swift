import OrigamiEngine
import SwiftUI

/// Images présentes sur le moteur, avec tirage d'une nouvelle image.
struct ImagesView: View {
    @Environment(EngineDesk.self) private var desk
    @State private var reference = ""
    @State private var pulling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TextField("", text: $reference, prompt: Text("postgres:17-alpine"))
                    .textFieldStyle(PaperFieldStyle())
                    .frame(maxWidth: 320)
                    .onSubmit(pull)
                Button(pulling ? "Tirage…" : "Tirer l'image", action: pull)
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                    .disabled(reference.isEmpty || pulling)
                Spacer()
                Text(summary).font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
            }
            .padding(22)
            CreaseRule(axis: .horizontal)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(desk.images) { image in
                        row(for: image)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
        }
    }

    private var summary: String {
        "\(desk.images.count) images, \(desk.images.reduce(0) { $0 + $1.size }.byteSize)"
    }

    private func row(for image: ContainerImage) -> ResourceRow {
        let used = image.containers > 0
        let created = image.createdAt.formatted(.relative(presentation: .named))
        return ResourceRow(
            mark: AnyView(FoldedSquare(paper: Kami.paper(used ? 4 : nil), size: 12)),
            title: image.displayName,
            subtitle: image.shortID,
            columns: [image.size.byteSize, created, usage(image)],
            removable: !used,
            removeHelp: used ? "Utilisée par un conteneur" : "Supprimer l'image"
        ) {
            Task { await desk.removeImage(image) }
        }
    }

    private func usage(_ image: ContainerImage) -> String {
        image.containers == 0 ? "inutilisée" : "\(image.containers) conteneur\(image.containers > 1 ? "s" : "")"
    }

    private func pull() {
        guard !reference.isEmpty else { return }
        pulling = true
        Task {
            if await desk.pull(reference) { reference = "" }
            pulling = false
        }
    }
}

struct VolumesView: View {
    @Environment(EngineDesk.self) private var desk

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(desk.volumes) { volume in
                    ResourceRow(
                        mark: AnyView(FoldedSquare(paper: Kami.paper((volume.usedBy ?? 0) > 0 ? 2 : nil), size: 12)),
                        title: volume.name,
                        subtitle: volume.composeProject.map { "stack \($0)" } ?? volume.driver,
                        columns: [
                            volume.size.map(\.byteSize) ?? "taille inconnue",
                            volume.usedBy.map { $0 == 0 ? "inutilisé" : "\($0) conteneur\($0 > 1 ? "s" : "")" } ?? "",
                        ],
                        removable: (volume.usedBy ?? 0) == 0,
                        removeHelp: (volume.usedBy ?? 0) == 0 ? "Supprimer le volume et ses données" : "Utilisé par un conteneur"
                    ) {
                        Task { await desk.removeVolume(volume) }
                    }
                }
            }
            .padding(22)
        }
        .task { await desk.refreshVolumes(sizes: true) }
    }
}

struct NetworksView: View {
    @Environment(EngineDesk.self) private var desk

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(desk.networks) { network in
                    ResourceRow(
                        mark: AnyView(FoldedSquare(paper: Kami.paper(network.isBuiltIn ? nil : 5), size: 12)),
                        title: network.name,
                        subtitle: "\(network.driver), \(network.scope)",
                        columns: [network.containers.isEmpty ? "aucun conteneur" : network.containers.joined(separator: ", ")],
                        removable: !network.isBuiltIn && network.containers.isEmpty,
                        removeHelp: network.isBuiltIn ? "Réseau du moteur" : "Supprimer le réseau"
                    ) {
                        Task { await desk.removeNetwork(network) }
                    }
                }
            }
            .padding(22)
        }
        .task { await desk.refreshNetworks() }
    }
}

/// Ligne générique d'une ressource du moteur.
private struct ResourceRow: View {
    let mark: AnyView
    let title: String
    let subtitle: String
    let columns: [String]
    let removable: Bool
    let removeHelp: String
    let remove: () -> Void
    @State private var hovering = false
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 12) {
            mark
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Kami.font(13.5)).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(Kami.mono(11)).foregroundStyle(Kami.inkSoft).lineLimit(1)
            }
            Spacer(minLength: 12)
            ForEach(columns.indices, id: \.self) { index in
                Text(columns[index])
                    .font(Kami.font(12))
                    .foregroundStyle(Kami.inkSoft)
                    .lineLimit(1)
                    .frame(width: index == columns.count - 1 ? 170 : 110, alignment: .trailing)
            }
            Button { confirming = true } label: { Label("Supprimer", systemImage: "trash") }
                .buttonStyle(ToolButtonStyle())
                .disabled(!removable)
                .help(removeHelp)
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(hovering ? Kami.sheet.opacity(0.6) : .clear)
        .onHover { hovering = $0 }
        .confirmationDialog("Supprimer « \(title) » ?", isPresented: $confirming) {
            Button("Supprimer", role: .destructive, action: remove)
        } message: {
            Text("Cette action est définitive.")
        }
    }
}
