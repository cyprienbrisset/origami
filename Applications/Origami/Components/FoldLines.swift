import OrigamiBranching
import OrigamiDomain
import SwiftUI

/// Dessine une ligne du graphe en notation de diagramme d'origami :
/// trait plein pour la lignée de main, pli vallée (tirets) pour les autres
/// branches, pli montagne (tiret-point) pour l'arête d'un merge.
/// Chaque tronçon prend la couleur de papier de sa branche.
struct FoldLines: View {
    let row: FoldRow
    let papers: RowPapers
    let isSelected: Bool

    static let laneWidth: CGFloat = 16
    static let rowHeight: CGFloat = 34

    private static let valley: [CGFloat] = [5, 3.5]
    private static let mountain: [CGFloat] = [7, 2.5, 1.5, 2.5]

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            for segment in row.upper {
                Self.stroke(segment, from: CGPoint(x: x(segment.from), y: 0), to: CGPoint(x: x(segment.to), y: mid),
                       paper: papers.upper[segment] ?? papers.node, in: &context)
            }
            for segment in row.lower {
                Self.stroke(segment, from: CGPoint(x: x(segment.from), y: mid), to: CGPoint(x: x(segment.to), y: size.height),
                       paper: papers.lower[segment] ?? papers.node, in: &context)
            }
            Self.drawNode(row.crease, paper: papers.node, isSelected: isSelected, at: CGPoint(x: x(row.lane), y: mid), in: &context)
        }
        .frame(width: CGFloat(max(row.laneCount, 1)) * Self.laneWidth + 8, height: Self.rowHeight)
        .accessibilityHidden(true)
    }

    private func x(_ lane: Int) -> CGFloat {
        CGFloat(lane) * Self.laneWidth + Self.laneWidth / 2 + 4
    }

    /// - Parameter horizontal: graphe couché (rouleau) : les courbes s'infléchissent selon x, et
    ///   la lignée de main devient une bande de papier plus large.
    static func stroke(_ segment: FoldSegment, from start: CGPoint, to end: CGPoint, paper index: Int,
                       horizontal: Bool = false, in context: inout GraphicsContext) {
        var path = Path()
        path.move(to: start)
        if horizontal ? start.y == end.y : start.x == end.x {
            path.addLine(to: end)
        } else if horizontal {
            let middle = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
        } else {
            let middle = (start.y + end.y) / 2
            path.addCurve(to: end, control1: CGPoint(x: start.x, y: middle), control2: CGPoint(x: end.x, y: middle))
        }
        let dash: [CGFloat] = switch segment.style {
        case .interlock: Self.mountain
        case .lineage: index == 0 ? [] : Self.valley
        }
        context.stroke(path, with: .color(Kami.paper(index >= 0 ? index : nil).face),
                       style: StrokeStyle(lineWidth: horizontal ? (index == 0 ? 4 : 2) : (index == 0 ? 2 : 1.6), lineCap: .butt, dash: dash))
    }

    static func drawNode(_ crease: Crease, paper node: Int, isSelected: Bool, at center: CGPoint, scale: CGFloat = 1, in context: inout GraphicsContext) {
        let paper = Kami.paper(node >= 0 ? node : nil)
        let size: CGFloat = (crease.kind == .merge ? 15 : 12) * scale
        let rect = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)

        if isSelected {
            // Commit consulté : cadre d'or (kin), comme la sélection de la ligne.
            context.fill(Path(rect.insetBy(dx: -4, dy: -4)), with: .color(Kami.board))
            context.stroke(Path(rect.insetBy(dx: -4, dy: -4)), with: .color(Kami.kin), lineWidth: 1.5)
        }

        switch crease.kind {
        case .merge:
            // Losange : deux feuilles emboîtées, deux facettes séparées par le pli.
            let top = CGPoint(x: center.x, y: rect.minY), right = CGPoint(x: rect.maxX, y: center.y)
            let bottom = CGPoint(x: center.x, y: rect.maxY), left = CGPoint(x: rect.minX, y: center.y)
            context.fill(Path { $0.addLines([top, right, bottom, top]) }, with: .color(paper.shade))
            context.fill(Path { $0.addLines([top, bottom, left, top]) }, with: .color(paper.face))
        case .root:
            // Carré : la feuille d'origine, encore à plat.
            context.fill(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(Kami.sheet))
            context.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(paper.face), lineWidth: 1.5)
        case .revert, .restore, .rollback:
            // Feuille retournée : on voit le revers.
            context.fill(Path(rect), with: .color(Kami.sheet))
            context.stroke(Path(rect.insetBy(dx: 0.75, dy: 0.75)), with: .color(paper.face), lineWidth: 1.5)
            context.fill(Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.closeSubpath()
            }, with: .color(paper.face))
        default:
            // Petit carré plié en diagonale.
            context.fill(Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }, with: .color(paper.face))
            context.fill(Path { path in
                path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }, with: .color(paper.shade))
        }
    }
}
