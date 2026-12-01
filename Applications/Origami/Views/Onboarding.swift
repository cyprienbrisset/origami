import OrigamiEngine
import OrigamiVirtualization
import SwiftUI

/// Présentation au premier lancement. Chaque étape ajoute un pli à la feuille :
/// carré à plat, premier pli, base préliminaire, grue.
struct OnboardingView: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(EngineController.self) private var controller
    let finish: () -> Void

    enum Step: Int, CaseIterable {
        case welcome, engine, terminal, project

        var title: String {
            switch self {
            case .welcome: "Bienvenue dans Origami"
            case .engine: "Le moteur"
            case .terminal: "Le terminal"
            case .project: "Votre premier projet"
            }
        }
    }

    @State private var step: Step = .welcome

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Étape \(step.rawValue + 1) sur \(Step.allCases.count)")
                    .font(Kami.font(11.5, .bold))
                    .foregroundStyle(Kami.inkSoft)
                Spacer()
                FoldingIllustration(stage: step.rawValue)
                    .frame(width: 220, height: 220)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
            .padding(32)
            .frame(width: 320)
            .background(Kami.board)

            CreaseRule(axis: .vertical)

            VStack(alignment: .leading, spacing: 0) {
                Text(step.title)
                    .font(Kami.font(26, .bold, relativeTo: .largeTitle))
                    .padding(.bottom, 18)
                Group {
                    switch step {
                    case .welcome: WelcomeStep()
                    case .engine: EngineStep()
                    case .terminal: TerminalStep()
                    case .project: ProjectStep(finish: finish)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                Spacer(minLength: 20)
                HStack {
                    if step != .welcome {
                        Button("Retour") { move(-1) }
                            .buttonStyle(PaperButtonStyle())
                    }
                    Spacer()
                    Button("Passer la présentation", action: finish)
                        .buttonStyle(.plain)
                        .font(Kami.font(12))
                        .foregroundStyle(Kami.inkSoft)
                        .padding(.trailing, 12)
                    if step != .project {
                        Button("Continuer") { move(1) }
                            .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Kami.sheet)
        }
        .foregroundStyle(Kami.ink)
        .font(Kami.font(13))
    }

    private func move(_ offset: Int) {
        if let next = Step(rawValue: step.rawValue + offset) { step = next }
    }
}

// MARK: - Étapes

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Origami fait tourner vos conteneurs, vos machines Linux et Kubernetes sur ce Mac, et versionne vos environnements comme du code.")
                .font(Kami.font(15))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            Idea(paper: Kami.paper(0), title: "Un moteur léger, sans autre logiciel",
                 text: "Une petite machine virtuelle Linux fait tourner Docker. Le CLI docker et Docker Compose fonctionnent comme d'habitude.")
            Idea(paper: Kami.paper(1), title: "Des branches d'environnement",
                 text: "Créez une branche, modifiez un service, comparez et fusionnez : chaque version de votre stack est gardée.")
            Idea(paper: Kami.paper(2), title: "Rien ne tourne en double",
                 text: "Ce qui est identique entre vos branches ne tourne qu'une fois, et la mémoire commune des images de base n'est occupée qu'une fois.")
        }
    }
}

private struct Idea: View {
    let paper: Kami.Paper
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            FoldedSquare(paper: paper, size: 16).padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Kami.font(14, .bold))
                Text(text).foregroundStyle(Kami.inkSoft).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EngineStep: View {
    @Environment(EngineDesk.self) private var desk
    @Environment(EngineController.self) private var controller
    @State private var settings = EngineSettings.load()
    @State private var saveError: String?

    private var connected: Bool {
        if case .connected = desk.connection { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Le moteur réserve une part de votre Mac à la machine virtuelle. Vous pourrez changer ces réglages plus tard.")
                .foregroundStyle(Kami.inkSoft)
                .fixedSize(horizontal: false, vertical: true)

            Field(label: "Processeurs : \(settings.cpus) sur \(EngineSettings.hostCores)") {
                Slider(value: Binding(get: { Double(settings.cpus) }, set: { settings.cpus = Int($0) }),
                       in: 1...Double(EngineSettings.hostCores), step: 1)
                    .frame(maxWidth: 360)
            }
            Field(label: "Mémoire : \((Double(settings.memoryMiB) / 1024).formatted(.number.precision(.fractionLength(1)))) Gio sur \(EngineSettings.hostMemoryMiB / 1024) Gio") {
                Slider(value: Binding(get: { Double(settings.memoryMiB) }, set: { settings.memoryMiB = UInt64($0) / 512 * 512 }),
                       in: 2048...Double(max(2048, EngineSettings.hostMemoryMiB * 3 / 4)), step: 512)
                    .frame(maxWidth: 360)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Mémoire dense", isOn: $settings.denseMemory)
                    .toggleStyle(.checkbox)
                    .font(Kami.font(13, .bold))
                Text("Les conteneurs semblables partagent leur mémoire de démarrage (jusqu'à −46 % mesuré). Contrepartie : le placement aléatoire en mémoire et l'aléa de hachage sont désactivés dans les conteneurs, ce qui convient au développement local.")
                    .font(Kami.font(12))
                    .foregroundStyle(Kami.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }

            HStack(spacing: 12) {
                if connected {
                    Label("Moteur en marche", systemImage: "checkmark")
                        .font(Kami.font(13, .bold))
                        .foregroundStyle(Kami.added)
                } else {
                    Button(controller.phase == .starting ? "Démarrage…" : "Enregistrer et démarrer le moteur") {
                        do {
                            try EngineSettings.save(settings)
                            saveError = nil
                        } catch {
                            saveError = error.localizedDescription
                            return
                        }
                        Task { await controller.start { await desk.connectIfAvailable() } }
                    }
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                    .disabled(controller.isBusy)
                    if controller.phase == .starting {
                        ProgressView().controlSize(.small)
                        Text("Le premier démarrage installe Docker dans la machine virtuelle (1 à 2 minutes).")
                            .font(Kami.font(12))
                            .foregroundStyle(Kami.inkSoft)
                    }
                }
            }
            if case .failed(let message) = controller.phase {
                Text(message).font(Kami.font(12)).foregroundStyle(Kami.removed)
            }
            if let saveError {
                Text(saveError).font(Kami.font(12)).foregroundStyle(Kami.removed)
            }
            if connected {
                Text("Les réglages s'appliquent au prochain démarrage du moteur.")
                    .font(Kami.font(12))
                    .foregroundStyle(Kami.inkFaint)
            }
        }
    }
}

private struct TerminalStep: View {
    @State private var current = DockerContext.current()
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if DockerContext.executable == nil {
                Text("Le CLI docker n'est pas installé sur ce Mac. Origami fonctionne sans lui ; installez-le plus tard si vous voulez taper vos commandes dans le terminal.")
                    .foregroundStyle(Kami.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Pour que `docker` et `docker compose` utilisent Origami, sélectionnez le contexte « origami ». Vos autres contextes restent disponibles.")
                    .foregroundStyle(Kami.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                if current == DockerContext.name {
                    Label("docker utilise Origami", systemImage: "checkmark")
                        .font(Kami.font(13, .bold))
                        .foregroundStyle(Kami.added)
                } else {
                    HStack(spacing: 12) {
                        Button("Utiliser Origami pour docker") {
                            message = DockerContext.configure()
                            current = DockerContext.current()
                        }
                        .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.paper(0))))
                        if let current {
                            Text("Contexte actuel : \(current)").font(Kami.font(12)).foregroundStyle(Kami.inkSoft)
                        }
                    }
                }
                if let message {
                    Text(message).font(Kami.font(12)).foregroundStyle(Kami.removed)
                }
            }
            Field(label: "Ou dans un terminal") {
                Text(DockerContext.commands)
                    .font(Kami.mono(12))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Kami.board.opacity(0.6))
                    .overlay(Rectangle().strokeBorder(Kami.crease))
            }
        }
    }
}

private struct ProjectStep: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Partez d'un modèle prêt à démarrer, ou versionnez une stack qui tourne déjà.")
                .foregroundStyle(Kami.inkSoft)
            ForEach(Array(ProjectTemplate.all.enumerated()), id: \.element.id) { index, template in
                TemplateCard(template: template, paper: Kami.paper(index + 1)) { create(template) }
            }
            HStack(spacing: 12) {
                if !desk.stacks.filter({ $0.project != nil }).isEmpty {
                    Button("Versionner une stack en marche") {
                        table.place = .containers
                        finish()
                    }
                    .buttonStyle(PaperButtonStyle())
                }
                Button("Plus tard", action: finish)
                    .buttonStyle(PaperButtonStyle())
            }
            .padding(.top, 6)
        }
    }

    private func create(_ template: ProjectTemplate) {
        guard table.importStack(template.sketch, named: template.id) else { return }
        finish()
        guard let sheet = table.selectedSheet, let flap = table.selectedFlap, case .connected = desk.connection else { return }
        Task { await press.start(flap, in: sheet, table: table, desk: desk) }
    }
}

private struct TemplateCard: View {
    let template: ProjectTemplate
    let paper: Kami.Paper
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: 14) {
                FoldedSquare(paper: paper, size: 18).padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text(template.name).font(Kami.font(14, .bold))
                    Text(template.summary).font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
                    Text(template.services.joined(separator: ", ")).font(Kami.mono(11)).foregroundStyle(Kami.inkFaint)
                }
                Spacer()
                Text("Créer et démarrer").font(Kami.font(12, .bold)).foregroundStyle(paper.face).opacity(hovering ? 1 : 0.6)
            }
            .padding(14)
            .background {
                PaperSheet(fold: 10, back: paper.face) { Color.clear }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Illustration

/// La feuille qui se plie au fil des étapes : chaque étape ajoute un pli.
struct FoldingIllustration: View {
    let stage: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<4) { index in
                Stage(index: index)
                    .opacity(index == stage ? 1 : 0)
                    .rotationEffect(.degrees(index == stage || reduceMotion ? 0 : -8))
                    .scaleEffect(index == stage || reduceMotion ? 1 : 0.94)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8), value: stage)
        .accessibilityHidden(true)
    }

    private struct Stage: View {
        let index: Int

        var body: some View {
            Canvas { context, size in
                let s = min(size.width, size.height)
                func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
                func fill(_ points: [CGPoint], _ color: Color) {
                    var path = Path()
                    path.addLines(points)
                    path.closeSubpath()
                    context.fill(path, with: .color(color))
                }
                func valley(_ a: CGPoint, _ b: CGPoint) {
                    var path = Path()
                    path.move(to: a)
                    path.addLine(to: b)
                    context.stroke(path, with: .color(Kami.paper(0).shade), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
                let face = Kami.paper(0).face
                let shade = Kami.paper(0).shade
                switch index {
                case 0:
                    // Carré à plat.
                    fill([p(0.15, 0.15), p(0.85, 0.15), p(0.85, 0.85), p(0.15, 0.85)], face)
                case 1:
                    // Premier pli : la diagonale, en pli vallée.
                    fill([p(0.15, 0.15), p(0.85, 0.15), p(0.85, 0.85), p(0.15, 0.85)], face)
                    fill([p(0.85, 0.15), p(0.85, 0.85), p(0.15, 0.85)], shade)
                    valley(p(0.15, 0.15), p(0.85, 0.85))
                case 2:
                    // Base préliminaire : losange à quatre facettes.
                    fill([p(0.5, 0.1), p(0.85, 0.5), p(0.5, 0.5)], face)
                    fill([p(0.85, 0.5), p(0.5, 0.9), p(0.5, 0.5)], shade)
                    fill([p(0.5, 0.9), p(0.15, 0.5), p(0.5, 0.5)], face)
                    fill([p(0.15, 0.5), p(0.5, 0.1), p(0.5, 0.5)], shade)
                    valley(p(0.5, 0.1), p(0.5, 0.9))
                default:
                    // La grue.
                    fill([p(0.06, 0.38), p(0.5, 0.56), p(0.36, 0.72)], face)               // aile gauche
                    fill([p(0.94, 0.38), p(0.5, 0.56), p(0.64, 0.72)], shade)              // aile droite
                    fill([p(0.36, 0.72), p(0.5, 0.56), p(0.64, 0.72), p(0.5, 0.86)], face) // corps
                    fill([p(0.42, 0.68), p(0.2, 0.18), p(0.26, 0.16), p(0.48, 0.62)], shade) // cou
                    fill([p(0.2, 0.18), p(0.1, 0.24), p(0.26, 0.16)], face)                // tête
                    fill([p(0.58, 0.68), p(0.84, 0.2), p(0.54, 0.62)], face)               // queue
                }
            }
        }
    }
}
