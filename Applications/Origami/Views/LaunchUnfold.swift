import AppKit
import SwiftUI

/// Au lancement, une feuille de papier origami à deux faces (recto washi blanc, verso indigo),
/// pliée en dix — cinq panneaux en accordéon sur deux rangées — se pose sur le bureau puis se
/// déplie sur de vraies charnières en perspective, avant de devenir l'interface.
struct LaunchUnfold: View {
    /// 0–1,2 s : le paquet se pose ; 1,2–6,2 s : l'accordéon s'ouvre ;
    /// 6,2–8,6 s : la rangée du bas bascule ; 8,6–10 s : la feuille se pose à plat.
    static let duration: TimeInterval = 10
    static let columns = 5

    let start: Date

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start)
            GeometryReader { geometry in
                Sheet(elapsed: elapsed, size: geometry.size)
            }
        }
        .accessibilityHidden(true)
    }

    /// Courbe douce, comme une main qui ouvre le papier sans à-coup.
    static func ease(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    static func progress(_ elapsed: Double, from start: Double, over length: Double) -> Double {
        ease((elapsed - start) / length)
    }

    private struct Sheet: View {
        let elapsed: Double
        let size: CGSize

        var body: some View {
            let columns = LaunchUnfold.columns
            let panel = CGSize(width: size.width / CGFloat(columns), height: size.height / 2)
            // Charnières de l'accordéon : repliées à ±180°, elles s'ouvrent l'une après l'autre en se chevauchant.
            let hinges: [Double] = (0..<columns).map { column in
                guard column > 0 else { return 0 }
                let opening = LaunchUnfold.progress(elapsed, from: 1.2 + Double(column - 1) * 0.95, over: 2.2)
                let folded = column % 2 == 1 ? Double.pi : -Double.pi
                return folded * (1 - opening)
            }
            // Charnière horizontale : la rangée du bas est repliée sous la rangée du haut.
            let bottomHinge = Double.pi * (1 - LaunchUnfold.progress(elapsed, from: 6.2, over: 2.4))

            // Position des plis le long de la chaîne : les panneaux repliés s'empilent au lieu de
            // s'aligner. L'étendue réelle sert à garder le papier centré pendant qu'il s'ouvre.
            var orientation = 0.0
            var edge: CGFloat = 0
            var minX: CGFloat = 0, maxX: CGFloat = 0
            for hinge in hinges {
                orientation += hinge
                edge += panel.width * CGFloat(cos(orientation))
                minX = min(minX, edge)
                maxX = max(maxX, edge)
            }
            let projected = maxX - minX
            let projectedHeight = panel.height * (1 + CGFloat(max(cos(bottomHinge), 0)))

            // Le paquet se pose : il descend, tourne légèrement et se stabilise.
            let landing = LaunchUnfold.progress(elapsed, from: 0, over: 1.2)
            // La marque disparaît dès que le premier pli commence à s'ouvrir.
            let markOpacity = 1 - LaunchUnfold.progress(elapsed, from: 1.2, over: 0.6)

            return ZStack(alignment: .topLeading) {
                // Tant qu'elle n'a pas dépassé la verticale, la rangée du bas est derrière la feuille.
                ZStack(alignment: .topLeading) {
                    Row(hinges: hinges, flip: 0, panel: panel, mark: markOpacity)
                        .zIndex(1)
                    Row(hinges: hinges, flip: bottomHinge, panel: panel, mark: 0)
                        .rotation3DEffect(.radians(bottomHinge), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.45)
                        .offset(y: panel.height)
                        .opacity(bottomHinge > .pi * 0.98 ? 0 : 1)
                        .zIndex(bottomHinge > .pi / 2 ? 0 : 2)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .offset(x: (size.width - projected) / 2 - minX, y: (size.height - projectedHeight) / 2)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.22 + 0.10 * (1 - landing)), radius: 22 - 8 * landing, x: 0, y: 14 * landing)
            .opacity(landing)
            .scaleEffect(0.92 + 0.08 * landing)
            .rotationEffect(.degrees(-5 * (1 - landing)))
            .offset(y: -30 * (1 - landing))
        }
    }

    /// Une rangée : cinq panneaux reliés en chaîne, chacun pivotant autour du pli qui le relie au précédent.
    private struct Row: View {
        let hinges: [Double]
        let flip: Double
        let panel: CGSize
        let mark: Double

        var body: some View {
            Chain(index: 0, hinges: hinges, orientation: 0, flip: flip, panel: panel, mark: mark)
        }
    }

    private struct Chain: View {
        let index: Int
        let hinges: [Double]
        let orientation: Double
        let flip: Double
        let panel: CGSize
        let mark: Double

        var body: some View {
            let own = orientation + hinges[index]
            HStack(spacing: 0) {
                Face(orientation: own, flip: flip, mark: index == hinges.count - 1 ? mark : 0)
                    .frame(width: panel.width, height: panel.height)
                if index + 1 < hinges.count {
                    Chain(index: index + 1, hinges: hinges, orientation: own, flip: flip, panel: panel, mark: mark)
                }
            }
            .rotation3DEffect(.radians(hinges[index]), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.45)
        }
    }

    /// Une face de panneau : recto washi ou verso indigo selon l'orientation, éclairée par l'avant.
    private struct Face: View {
        let orientation: Double
        let flip: Double
        let mark: Double

        var body: some View {
            let facing = cos(orientation) * cos(flip)
            let showsBack = facing < 0
            let light = abs(facing)
            ZStack {
                Rectangle().fill(showsBack ? Kami.paper(0).face : Kami.sheet)
                WashiFibers(dark: showsBack)
                // Plus le panneau est incliné, moins il reçoit de lumière.
                Rectangle().fill(.black.opacity(0.38 * (1 - light)))
                // Léger liseré de pli sur le bord.
                HStack { Rectangle().fill(.black.opacity(0.06)).frame(width: 1); Spacer() }
                if mark > 0 && !showsBack {
                    VStack(spacing: 10) {
                        FoldedSquare(paper: Kami.paper(0), size: 22)
                        Text("Origami")
                            .font(Kami.font(17, .bold))
                            .foregroundStyle(Kami.paper(0).face)
                            .tracking(1.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .opacity(mark * light)
                }
            }
        }
    }

    /// Fibres du papier washi : quelques traits fins et fixes, à peine visibles.
    private struct WashiFibers: View {
        let dark: Bool

        var body: some View {
            Canvas { context, size in
                var generator = SeededGenerator(seed: 7)
                // Fibres longues, presque droites, orientées dans le sens de la feuille, à peine visibles.
                let count = Int(size.width * size.height / 9000)
                for _ in 0..<count {
                    let x = CGFloat.random(in: 0...size.width, using: &generator)
                    let y = CGFloat.random(in: 0...size.height, using: &generator)
                    let length = CGFloat.random(in: 14...40, using: &generator)
                    let angle = Double.random(in: -0.35...0.35, using: &generator)
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x + length * CGFloat(cos(angle)), y: y + length * CGFloat(sin(angle))))
                    context.stroke(path, with: .color(dark ? .white.opacity(0.05) : .black.opacity(0.025)), lineWidth: 0.5)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Générateur pseudo-aléatoire à graine fixe : les fibres sont les mêmes à chaque image.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Rideau de lancement : la feuille qui se déplie est dessinée dans un panneau sans bordure,
/// transparent et insensible aux clics, posé exactement sur l'emplacement de la fenêtre. La fenêtre
/// de l'application reste invisible pendant qu'elle charge ; à la fin, la feuille se fond en elle.
/// On ne voit donc jamais de fenêtre pendant l'animation : seulement le papier sur le bureau.
struct LaunchCurtain: NSViewRepresentable {
    let start: Date
    let revealed: Bool

    @MainActor
    final class Coordinator {
        var panel: NSPanel?
        var shownFor: NSWindow?
        var finished = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Vue qui prévient dès qu'elle est installée dans sa fenêtre, avant que celle-ci ne s'affiche.
    final class WindowWatcher: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> WindowWatcher {
        let view = WindowWatcher()
        let coordinator = context.coordinator
        view.onWindow = { window in update(window, coordinator) }
        return view
    }

    func updateNSView(_ view: WindowWatcher, context: Context) {
        let coordinator = context.coordinator
        view.onWindow = { window in update(window, coordinator) }
        if let window = view.window { update(window, coordinator) }
    }

    private func update(_ window: NSWindow?, _ coordinator: Coordinator) {
        guard let window, !coordinator.finished else { return }
        if coordinator.panel == nil {
            window.alphaValue = 0
            let panel = NSPanel(
                contentRect: window.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .floating
            panel.collectionBehavior = [.transient, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: LaunchUnfold(start: start).ignoresSafeArea())
            panel.orderFrontRegardless()
            coordinator.panel = panel
            coordinator.shownFor = window
        }
        guard revealed, let panel = coordinator.panel else { return }
        coordinator.finished = true
        panel.setFrame(window.frame, display: true)
        NSAnimationContext.runAnimationGroup({ animation in
            animation.duration = 0.35
            window.animator().alphaValue = 1
            panel.animator().alphaValue = 0
        }, completionHandler: {
            // Appelé sur le fil principal à la fin du fondu.
            MainActor.assumeIsolated {
                coordinator.panel?.orderOut(nil)
                coordinator.panel = nil
            }
        })
    }
}
