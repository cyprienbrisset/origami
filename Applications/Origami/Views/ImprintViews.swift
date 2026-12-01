import OrigamiDomain
import OrigamiPress
import SwiftUI

/// Onglet « Données » d'un commit : les instantanés de données pris sur ce commit, et ce qu'on peut
/// en faire (les remettre en place, démarrer une branche dessus, les supprimer).
struct ImprintList: View {
    @Environment(FoldingTable.self) private var table
    let crease: Crease

    var body: some View {
        let imprints = table.imprints(of: crease)
        VStack(alignment: .leading, spacing: 14) {
            Text("Un instantané fige les volumes d'une branche en marche (bases, fichiers) et les rattache à ce commit. "
                 + "Il est pris en une fraction de seconde et ne coûte que les blocs modifiés ensuite.")
                .font(Kami.font(12))
                .foregroundStyle(Kami.inkSoft)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if imprints.isEmpty {
                Text("Aucun instantané sur ce commit. Démarrez la branche, puis « Figer les données » dans son bandeau.")
                    .font(Kami.font(12.5))
                    .foregroundStyle(Kami.inkFaint)
                    .padding(.top, 6)
            }
            ForEach(imprints) { imprint in
                ImprintCard(imprint: imprint)
            }
        }
    }
}

private struct ImprintCard: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    let imprint: Imprint

    @State private var exclusive: Int64?
    @State private var confirmRestore = false
    @State private var confirmDelete = false
    @State private var naming = false
    @State private var branchName = ""
    @State private var notes: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Hanko(glyph: "写", size: 22, tilt: -4, filled: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(imprint.message.isEmpty ? "Instantané \(imprint.shortID)" : imprint.message)
                        .font(Kami.font(13.5, .semibold))
                        .lineLimit(2)
                    Text("\(branchName(of: imprint)) · \(imprint.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(Kami.font(11.5))
                        .foregroundStyle(Kami.inkSoft)
                }
                Spacer()
                if let exclusive {
                    Text(verbatim: exclusive.byteSize)
                        .font(Kami.font(11.5))
                        .monospacedDigit()
                        .foregroundStyle(Kami.inkSoft)
                        .help("Blocs que cet instantané est seul à retenir")
                }
            }
            FlowLayout(spacing: 6) {
                ForEach(imprint.layers, id: \.facetID) { layer in
                    Text(layer.facetName)
                        .font(Kami.font(11.5))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Kami.crease))
                }
            }
            ForEach(notes, id: \.self) { note in
                Text(note).font(Kami.font(11.5)).foregroundStyle(Kami.paper(2).face)
            }
            HStack(spacing: 8) {
                if let flap = table.selectedFlap {
                    Button("Restaurer sur \(flap.name)…") { confirmRestore = true }
                        .buttonStyle(PaperButtonStyle())
                        .fixedSize()
                        .help("Remet ces données dans les volumes de \(flap.name) ; ce qui y a été écrit depuis est perdu.")
                }
                Button("Nouvelle branche…") {
                    branchName = ""
                    naming = true
                }
                .buttonStyle(PaperButtonStyle())
                .fixedSize()
                .help("Crée une branche depuis ce commit et la démarre sur ces données.")
                Spacer()
                Button("Supprimer", role: .destructive) { confirmDelete = true }
                    .buttonStyle(.plain)
                    .font(Kami.font(12))
                    .foregroundStyle(Kami.inkSoft)
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(table.selectedSheet.map(press.isBusy) ?? true || !isConnected)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Kami.sheetBack.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Kami.crease))
        .task(id: "\(imprint.id)-\(isConnected)") {
            guard isConnected else { return }
            exclusive = await press.exclusiveBytes(of: imprint, desk: desk)
        }
        .confirmationDialog("Restaurer les données de l'instantané \(imprint.shortID) ?", isPresented: $confirmRestore) {
            Button("Restaurer", role: .destructive) {
                guard let sheet = table.selectedSheet, let flap = table.selectedFlap else { return }
                Task { notes = await press.restore(imprint, on: flap, in: sheet, table: table, desk: desk) }
            }
        } message: {
            Text("Les volumes \(imprint.layers.map(\.facetName).joined(separator: ", ")) de \(table.selectedFlap?.name ?? "la branche") "
                 + "reprennent leur état figé. Les conteneurs qui les montent redémarrent.")
        }
        .confirmationDialog("Supprimer l'instantané \(imprint.shortID) ?", isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) {
                guard let sheet = table.selectedSheet else { return }
                Task { await press.discard(imprint, in: sheet, table: table, desk: desk) }
            }
        } message: {
            Text("Les données figées sont effacées de la VM. Les branches qui en sont parties gardent les leurs.")
        }
        .alert("Nouvelle branche sur ces données", isPresented: $naming) {
            TextField("nom de la branche", text: $branchName)
            Button("Créer et démarrer") {
                let name = branchName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, let sheet = table.selectedSheet else { return }
                Task { await press.branch(named: name, from: imprint, in: sheet, table: table, desk: desk) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("La branche part du commit de l'instantané ; ses volumes partent des données figées et lui restent propres.")
        }
    }

    private var isConnected: Bool {
        if case .connected = desk.connection { return true }
        return false
    }

    private func branchName(of imprint: Imprint) -> String {
        guard let sheet = table.selectedSheet, let id = imprint.flapID else { return "branche supprimée" }
        return table.flaps(of: sheet).first { $0.id == id }?.name ?? "branche supprimée"
    }
}

/// Bouton du bandeau d'une branche en marche : figer ses données, avec un message facultatif.
struct SnapshotButton: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    let sheet: Sheet
    let flap: Flap

    @State private var asking = false
    @State private var message = ""

    var body: some View {
        Button("Figer les données") {
            message = ""
            asking = true
        }
        .buttonStyle(PaperButtonStyle())
        .help("Instantané des volumes de la branche, rattaché à son commit courant (retrouvé dans l'onglet Données du commit).")
        .alert("Figer les données de \(flap.name)", isPresented: $asking) {
            TextField("message (facultatif)", text: $message)
            Button("Figer") {
                Task {
                    if await press.snapshot(flap, in: sheet, message: message, table: table, desk: desk) != nil {
                        table.selectedCreaseID = flap.headCreaseID
                    }
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les volumes sont figés en lecture seule, sans arrêter la branche (point de contrôle Postgres d'abord).")
        }
    }
}
