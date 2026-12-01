import OrigamiBranching
import OrigamiDomain
import OrigamiEngine
import SwiftUI

/// Bandeau en tête de l'historique : la branche sélectionnée tourne-t-elle, et avec quels plis ?
struct PressStrip: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(EngineController.self) private var controller

    var body: some View {
        if let sheet = table.selectedSheet, let flap = table.selectedFlap {
            let paper = table.paper(of: flap)
            let running = desk.runningFlaps(sheet: sheet.id)
            let isRunning = running.contains(flap.id)
            let isAsleep = isRunning && desk.asleepFlaps(sheet: sheet.id).contains(flap.id)
            let plan = press.plies(for: sheet, running: running, table: table)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    StateSquare(paper: paper, running: isRunning, asleep: isAsleep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(flap.name).font(Kami.font(14, .bold))
                        Text(isAsleep ? "Endormie — se réveille à la première connexion sur un de ses ports"
                                      : status(isRunning: isRunning, plan: plan, running: running))
                            .font(Kami.font(11.5))
                            .foregroundStyle(Kami.inkSoft)
                        if isRunning, let cost = desk.cost(of: flap.id) { CostLine(cost: cost) }
                    }
                    Spacer()
                    action(sheet: sheet, flap: flap, paper: paper, isRunning: isRunning, isAsleep: isAsleep)
                }
                if isRunning, let plan {
                    PlyChips(plies: plan.plies(for: flap.id).filter { $0.kind == .container }, flap: flap, names: names(sheet))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                PaperSheet(fold: 10, back: paper.face) { Color.clear }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private func action(sheet: Sheet, flap: Flap, paper: Kami.Paper, isRunning: Bool, isAsleep: Bool) -> some View {
        if case .connected = desk.connection {
            if press.isBusy(sheet) {
                ProgressView().controlSize(.small)
            } else if isRunning {
                HStack(spacing: 8) {
                    if isAsleep {
                        Button("Réveiller") { Task { await press.wake(flap, in: sheet, desk: desk) } }
                            .buttonStyle(PaperButtonStyle(prominence: .filled(paper)))
                            .help("Dégèle les conteneurs de la branche.")
                    } else {
                        SnapshotButton(sheet: sheet, flap: flap)
                        Button("Endormir") { Task { await press.sleep(flap, in: sheet, desk: desk) } }
                            .buttonStyle(PaperButtonStyle())
                            .help("Gèle les conteneurs propres de la branche et rend leur mémoire ; les services communs à une branche éveillée continuent. Une connexion sur un port publié la réveille.")
                    }
                    Button("Arrêter la branche") { Task { await press.stop(flap, in: sheet, table: table, desk: desk) } }
                        .buttonStyle(PaperButtonStyle())
                }
                .fixedSize()
            } else {
                Button("Démarrer la branche") { Task { await press.start(flap, in: sheet, table: table, desk: desk) } }
                    .buttonStyle(PaperButtonStyle(prominence: .filled(paper)))
                    .fixedSize()
                    .help("Démarre les services de la branche ; ceux identiques à une branche déjà en marche sont partagés.")
            }
        } else {
            Button(controller.phase == .starting ? "Démarrage du moteur…" : "Démarrer le moteur") {
                Task { await controller.start { await desk.connectIfAvailable() } }
            }
            .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
            .fixedSize()
            .disabled(controller.isBusy)
        }
    }

    private func names(_ sheet: Sheet) -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: table.flaps(of: sheet).map { ($0.id, $0.name) })
    }

    private func status(isRunning: Bool, plan: PlyPlan?, running: Set<UUID>) -> String {
        guard case .connected = desk.connection else { return "Moteur arrêté" }
        guard isRunning, let plan else { return running.isEmpty ? "Arrêtée" : "Arrêtée — \(running.count) autre(s) branche(s) en marche" }
        let containers = plan.plies.filter { $0.kind == .container }
        let services = containers.reduce(0) { $0 + $1.flaps.count }
        let shared = services - containers.count
        let branches = running.count
        guard branches > 1 else { return "En marche" }
        let saving = shared > 0 ? " (\(shared) en commun)" : ""
        return "En marche avec \(branches - 1) autre\(branches > 2 ? "s" : "") branche\(branches > 2 ? "s" : "") · \(containers.count) conteneurs pour \(services) services\(saving)"
    }
}

/// Carré d'état : plié si la branche tourne (estompé si elle dort), à plat sinon.
private struct StateSquare: View {
    let paper: Kami.Paper
    let running: Bool
    var asleep = false

    var body: some View {
        Group {
            if running {
                FoldedSquare(paper: paper, size: 16).opacity(asleep ? 0.4 : 1)
            } else {
                Rectangle().strokeBorder(paper.face, lineWidth: 1.5).frame(width: 16, height: 16)
            }
        }
        .accessibilityLabel(asleep ? "Endormie" : running ? "En marche" : "Arrêtée")
    }
}

/// Coût d'une branche (pliage profond) : mémoire propre, part des services communs, zram, CPU.
struct CostLine: View {
    let cost: FlapCost

    var body: some View {
        HStack(spacing: 10) {
            item("propre", cost.ownBytes.byteSize, help: "Mémoire rendue si la branche s'arrête (coût marginal).")
            if cost.sharedBytes > 0 {
                item("commun", cost.sharedBytes.byteSize, help: "Part des services communs avec d'autres branches.")
            }
            if cost.swappedBytes > 0 {
                item("compressé", cost.swappedBytes.byteSize, help: "Mémoire confiée à zram, compressée en RAM.")
            }
            if cost.ksmMergedBytes > 0 {
                item("fusionné", cost.ksmMergedBytes.byteSize, help: "Pages identiques fusionnées entre conteneurs (KSM).")
            }
            item("CPU", "\(Int(cost.cpuPercent.rounded())) %", help: "En pourcentage d'un cœur.")
        }
        .font(Kami.font(11))
    }

    private func item(_ label: String, _ value: String, help: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Kami.inkFaint)
            Text(verbatim: value).foregroundStyle(Kami.inkSoft).monospacedDigit()
        }
        .help(help)
    }
}

/// Services de la branche : propres (une feuille) ou communs (feuilles empilées).
private struct PlyChips: View {
    let plies: [Ply]
    let flap: Flap
    let names: [UUID: String]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(plies) { ply in
                HStack(spacing: 6) {
                    if ply.isShared {
                        ZStack {
                            Rectangle().fill(Kami.sheetBack).frame(width: 10, height: 10).offset(x: 3, y: -3)
                            Rectangle().fill(Kami.paper(1).face).frame(width: 10, height: 10)
                        }
                        .frame(width: 14, height: 14)
                    } else {
                        Rectangle().fill(Kami.inkFaint).frame(width: 10, height: 10)
                    }
                    Text(ply.facetName).font(Kami.font(12, .semibold))
                    Text(ply.isShared ? "commun avec \(others(ply))" : "propre")
                        .font(Kami.font(11))
                        .foregroundStyle(Kami.inkSoft)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .overlay(Rectangle().strokeBorder(Kami.crease))
                .help(ply.isShared
                      ? "Une seule instance sert ces branches : configuration et dépendances identiques."
                      : "Instance propre à cette branche : sa configuration ou ses dépendances diffèrent.")
            }
        }
    }

    private func others(_ ply: Ply) -> String {
        ply.flaps.filter { $0 != flap.id }.compactMap { names[$0] }.sorted().joined(separator: ", ")
    }
}

/// Disposition en lignes qui passent à la ligne suivante quand la largeur manque.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Saisie des secrets manquants : enregistrés dans le Keychain, jamais dans l'historique.
struct SecretsSheet: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(\.dismiss) private var dismiss
    let request: SecretRequest
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ces valeurs sont enregistrées dans le trousseau de votre Mac. Elles ne sont jamais écrites dans l'historique du projet.")
                .font(Kami.font(12.5))
                .foregroundStyle(Kami.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(request.names, id: \.self) { name in
                Field(label: name) {
                    SecureField("", text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }))
                        .textFieldStyle(PaperFieldStyle())
                }
            }
        }
        .padding(20)
        .sheetChrome(
            title: "Secrets de « \(request.sheet.name) »",
            action: "Enregistrer et démarrer",
            disabled: request.names.contains { (values[$0] ?? "").isEmpty }
        ) {
            let request = request
            let values = values
            dismiss()
            Task { await press.provide(values, for: request, table: table, desk: desk) }
        }
    }
}
