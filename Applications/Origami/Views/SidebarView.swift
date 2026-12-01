import OrigamiDomain
import SwiftUI

/// Les branches du projet, chacune une feuille de couleur. La branche active est
/// dépliée en bandeau ; les autres sont de petits carrés pliés.
struct SidebarView: View {
    @Environment(FoldingTable.self) private var table

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let sheet = table.selectedSheet {
                    SectionTitle(text: "Branches")
                    VStack(spacing: 2) {
                        ForEach(table.flaps(of: sheet)) { flap in
                            FlapTab(flap: flap, isActive: flap.id == sheet.activeFlapID)
                        }
                    }
                    let tags = table.tags[sheet.id] ?? []
                    if !tags.isEmpty {
                        SectionTitle(text: "Tags")
                            .padding(.top, 22)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(tags, id: \.name) { tag in
                                TagRow(tag: tag)
                            }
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
    @State private var hovering = false
    let flap: Flap
    let isActive: Bool

    private var isSelected: Bool { table.selection?.flapID == flap.id }

    var body: some View {
        let paper = table.paper(of: flap)

        Button {
            table.selection = FlapSelection(sheetID: flap.sheetID, flapID: flap.id)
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
                if flap.protected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .help("Branche protégée")
                }
            }
            .foregroundStyle(isActive ? paper.text : Kami.ink)
            .padding(.leading, isActive ? 14 : 18)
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
