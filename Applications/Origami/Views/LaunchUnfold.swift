import AppKit
import SwiftUI

/// Au lancement, une grue en papier origami (verso indigo à l'extérieur) se déplie à rebours de
/// son pliage — base de l'oiseau, base préliminaire, éclosion en carré —, se retourne côté washi,
/// puis s'étire jusqu'au format de la fenêtre et devient l'interface.
///
/// La feuille est découpée en huit facettes triangulaires (les plis de la base préliminaire) ;
/// chaque étape du pliage est une position de ces facettes, et l'animation passe de l'une à l'autre.
/// Une facette qui se retourne s'écrase puis réapparaît sur son autre face, comme du papier.
struct LaunchUnfold: View {
    static let duration: TimeInterval = 10

    let start: Date

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start)
            Canvas { context, size in
                Origami.draw(elapsed: elapsed, in: &context, size: size)
            }
        }
        .accessibilityHidden(true)
    }

}

private enum Origami {
    typealias Facet = (CGPoint, CGPoint, CGPoint)

    struct Stage {
        let facets: [Facet]
        /// Face visible de chaque facette : vrai = verso indigo.
        let back: [Bool]
        /// Éclairage de chaque facette (0 = pleine lumière).
        let shade: [Double]
        /// Ordre de dessin (du fond vers l'avant).
        let order: [Int]
    }

    static func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    // Repère : feuille carrée de côté 1, centrée en (0, 0), y vers le bas.
    static let o = pt(0, 0)
    static let a = pt(-0.5, -0.5), b = pt(0.5, -0.5), c = pt(0.5, 0.5), d = pt(-0.5, 0.5)
    static let mt = pt(0, -0.5), mr = pt(0.5, 0), mb = pt(0, 0.5), ml = pt(-0.5, 0)

    static func ease(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    /// Base de l'oiseau : losange allongé, ailes en haut, cou et queue en deux rabats étroits vers le bas.
    static let birdBase = Stage(
        facets: [
            (pt(0.00, 0.06), pt(-0.01, 0.48), pt(-0.08, 0.09)),     // rabat du cou
            (pt(-0.01, 0.48), pt(-0.07, 0.37), pt(0.02, 0.37)),     // pointe de la tête
            (pt(0.00, -0.48), pt(-0.17, 0.00), pt(0.00, 0.02)),     // aile gauche
            (pt(0.00, -0.48), pt(0.17, 0.00), pt(0.00, 0.02)),      // aile droite
            (pt(0.00, 0.06), pt(0.01, 0.48), pt(0.08, 0.09)),       // rabat de la queue
            (pt(-0.17, 0.00), pt(0.00, 0.02), pt(-0.02, 0.10)),     // corps gauche
            (pt(0.17, 0.00), pt(0.00, 0.02), pt(0.02, 0.10)),       // corps droit
            (pt(-0.02, 0.04), pt(0.02, 0.04), pt(0.00, 0.08)),      // repli intérieur
        ],
        back: Array(repeating: true, count: 8),
        shade: [0.16, 0.08, 0.0, 0.24, 0.06, 0.10, 0.26, 0.3],
        order: [7, 5, 6, 0, 1, 4, 3, 2]
    )

    /// La grue s'obtient depuis la base de l'oiseau par des rotations rigides autour des plis :
    /// ailes qui s'ouvrent, cou et queue qui se relèvent. `u` = 1 : grue ; 0 : base de l'oiseau.
    static func crane(_ u: Double) -> [Facet] {
        func rotate(_ p: CGPoint, around c: CGPoint, by angle: Double) -> CGPoint {
            let dx = Double(p.x - c.x), dy = Double(p.y - c.y)
            return pt(Double(c.x) + dx * cos(angle) - dy * sin(angle), Double(c.y) + dx * sin(angle) + dy * cos(angle))
        }
        func turn(_ f: Facet, _ c: CGPoint, _ angle: Double) -> Facet {
            (rotate(f.0, around: c, by: angle * u), rotate(f.1, around: c, by: angle * u), rotate(f.2, around: c, by: angle * u))
        }
        let bird = birdBase.facets
        let neckPivot = pt(-0.04, 0.07), tailPivot = pt(0.04, 0.07)
        var neck = turn(bird[0], neckPivot, 2.25)
        var head = turn(bird[1], neckPivot, 2.25)
        // La tête se replie vers le bas au bout du cou.
        let tip = neck.1
        // La tête se replie vers le bas, comme le bec d'une grue.
        head = (rotate(head.0, around: tip, by: 2.4 * u), rotate(head.1, around: tip, by: 2.4 * u), rotate(head.2, around: tip, by: 2.4 * u))
        neck = (neck.0, neck.1, neck.2)
        return [
            neck, head,
            turn(bird[2], pt(0, 0.02), -0.5),
            turn(bird[3], pt(0, 0.02), 0.5),
            turn(bird[4], tailPivot, -2.25),
            bird[5], bird[6], bird[7],
        ]
    }

    /// Base préliminaire : losange des huit facettes empilées (le centre de la feuille en bas).
    static let preliminary: Stage = {
        let n = pt(0, -0.36), e = pt(0.36, 0), s = pt(0, 0.36), w = pt(-0.36, 0)
        return Stage(
            facets: [(s, n, w), (s, w, n), (s, n, e), (s, e, n), (s, n, w), (s, w, n), (s, n, e), (s, e, n)],
            back: Array(repeating: true, count: 8),
            shade: [0.0, 0.18, 0.22, 0.04, 0.0, 0.18, 0.22, 0.04],
            order: [1, 3, 5, 7, 6, 4, 2, 0]
        )
    }()

    /// Carré à plat, plis encore marqués : une facette sur deux montre encore son verso pendant l'éclosion.
    static let square = Stage(
        facets: [(o, a, mt), (o, mt, b), (o, b, mr), (o, mr, c), (o, c, mb), (o, mb, d), (o, d, ml), (o, ml, a)],
        back: Array(repeating: true, count: 8),
        shade: [0.0, 0.06, 0.0, 0.06, 0.0, 0.06, 0.0, 0.06],
        order: [0, 1, 2, 3, 4, 5, 6, 7]
    )

    static func mix(_ p: CGPoint, _ q: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
    }

    /// Interpolation en coordonnées polaires autour du centre : les facettes s'ouvrent en éventail.
    static func bloom(_ p: CGPoint, _ q: CGPoint, _ t: Double) -> CGPoint {
        let rp = hypot(Double(p.x), Double(p.y)), rq = hypot(Double(q.x), Double(q.y))
        guard rp > 0.01, rq > 0.01 else { return mix(p, q, t) }
        let ap = atan2(Double(p.y), Double(p.x))
        var aq = atan2(Double(q.y), Double(q.x))
        while aq - ap > .pi { aq -= 2 * .pi }
        while aq - ap < -.pi { aq += 2 * .pi }
        let r = rp + (rq - rp) * t, angle = ap + (aq - ap) * t
        return pt(r * cos(angle), r * sin(angle))
    }

    static func draw(elapsed: Double, in context: inout GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height) * 0.78
        let center = CGPoint(x: size.width / 2, y: size.height / 2)

        // Apparition et léger flottement de la grue.
        let appear = ease(elapsed / 1.2)
        let float = elapsed < 1.8 ? sin(elapsed * 2.4) * 6 * (1 - elapsed / 1.8) : 0

        var facets: [Facet]
        var back = Array(repeating: true, count: 8)
        var shade: [Double]
        var order: [Int]
        var stretch = 0.0
        var turnover = 1.0
        var flat = false

        if elapsed < 3.6 {
            // Grue → base de l'oiseau : rotations autour des plis.
            let u = 1 - ease((elapsed - 1.6) / 2.0)
            facets = crane(u)
            shade = birdBase.shade
            // Grue : ailes au fond, puis le corps, puis le cou, la tête et la queue dressés devant.
            order = u > 0.5 ? [3, 2, 7, 5, 6, 4, 0, 1] : birdBase.order
        } else if elapsed < 5.0 {
            // Base de l'oiseau → base préliminaire : les rabats remontent et s'élargissent.
            let t = ease((elapsed - 3.6) / 1.4)
            facets = (0..<8).map { k in
                (mix(birdBase.facets[k].0, preliminary.facets[k].0, t), mix(birdBase.facets[k].1, preliminary.facets[k].1, t),
                 mix(birdBase.facets[k].2, preliminary.facets[k].2, t))
            }
            shade = (0..<8).map { birdBase.shade[$0] + (preliminary.shade[$0] - birdBase.shade[$0]) * t }
            order = t < 0.5 ? birdBase.order : preliminary.order
        } else if elapsed < 7.6 {
            // Base préliminaire → carré : éclosion en éventail ; une facette sur deux se retourne.
            let t = ease((elapsed - 5.0) / 2.6)
            facets = (0..<8).map { k in
                (bloom(preliminary.facets[k].0, square.facets[k].0, t), bloom(preliminary.facets[k].1, square.facets[k].1, t),
                 bloom(preliminary.facets[k].2, square.facets[k].2, t))
            }
            back = (0..<8).map { k in k % 2 == 0 || t < 0.5 }
            shade = (0..<8).map { k in preliminary.shade[k] * (1 - t) + square.shade[k] * t + (k % 2 == 1 ? 0.3 * (1 - abs(2 * t - 1)) : 0) }
            order = t < 0.5 ? preliminary.order : square.order
        } else {
            // Carré → retournement côté washi → étirement au format de la fenêtre.
            facets = square.facets
            shade = square.shade
            order = square.order
            turnover = cos(.pi * ease((elapsed - 7.6) / 1.0))
            back = Array(repeating: turnover > 0, count: 8)
            stretch = ease((elapsed - 8.6) / 1.3)
            flat = true
        }

        let width = side + (size.width - side) * stretch
        let height = side + (size.height - side) * stretch
        func screen(_ p: CGPoint) -> CGPoint {
            CGPoint(x: center.x + p.x * width * abs(turnover), y: center.y + p.y * height + float)
        }

        context.opacity = appear
        if stretch < 1 {
            var silhouette = Path()
            for f in facets {
                silhouette.addLines([screen(f.0), screen(f.1), screen(f.2)])
                silhouette.closeSubpath()
            }
            context.drawLayer { layer in
                layer.opacity = 1 - stretch
                layer.addFilter(.shadow(color: .black.opacity(0.32), radius: 20, x: 0, y: 16))
                layer.fill(silhouette, with: .color(Kami.paper(0).shade))
            }
        }

        for k in order {
            let f = facets[k]
            var path = Path()
            path.addLines([screen(f.0), screen(f.1), screen(f.2)])
            path.closeSubpath()
            context.fill(path, with: .color(back[k] ? Kami.paper(0).face : Kami.sheet))
            let dim = shade[k] + (flat ? 0.30 * (1 - abs(turnover)) : 0)
            if dim > 0.005 {
                context.fill(path, with: .color(.black.opacity(min(dim, 0.6))))
            }
            let crease = flat ? 0.12 * (1 - stretch) : 0.18
            if crease > 0.01 {
                context.stroke(path, with: .color((back[k] ? Color.white : .black).opacity(crease)), lineWidth: 0.8)
            }
        }
        context.opacity = 1
    }
}

/// Générateur pseudo-aléatoire à graine fixe.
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
