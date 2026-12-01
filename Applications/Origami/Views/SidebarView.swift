import OrigamiDomain
import SwiftUI

struct SidebarView: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        @Bindable var table = table

        List(selection: $table.selection) {
            ForEach(table.sheets) { sheet in
                Section {
                    ForEach(table.flaps(of: sheet)) { flap in
                        FlapRow(flap: flap, isActive: flap.id == sheet.activeFlapID)
                            .tag(FlapSelection(sheetID: sheet.id, flapID: flap.id))
                            .contextMenu { FlapMenu(flap: flap, isActive: flap.id == sheet.activeFlapID) }
                    }
                } header: {
                    HStack {
                        Text(sheet.name)
                        Spacer()
                        Text(sheet.kind == .kubernetes ? "Kubernetes" : "Complet")
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Button { table.presentation = .newProject } label: {
                    Label("Nouveau projet", systemImage: "plus.rectangle.on.rectangle")
                }
                .help("Nouveau projet (⌘N)")
            }
        }
    }
}

private struct FlapRow: View {
    @Environment(FoldingTable.self) private var table
    let flap: Flap
    let isActive: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isActive ? "smallcircle.filled.circle" : "circle")
                .foregroundStyle(isActive ? Washi.lane(table.lane(of: flap.headCreaseID)) : .secondary)
                .help(isActive ? "Branche active" : "")
            Text(flap.name)
                .fontWeight(isActive ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: 4)
            if flap.protected {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Branche protégée")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(flap.name)\(isActive ? ", branche active" : "")\(flap.protected ? ", protégée" : "")")
    }
}

private struct FlapMenu: View {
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
