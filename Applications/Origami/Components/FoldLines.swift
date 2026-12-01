import OrigamiBranching
import OrigamiDomain
import SwiftUI

/// Dessine une ligne du graphe en notation de diagramme d'origami :
/// trait plein pour la lignée principale, pli vallée (tirets) pour les autres
/// rabats, pli montagne (tiret-point) pour l'arête d'un merge.
struct FoldLines: View {
    let row: FoldRow
    let isSelected: Bool

    static let laneWidth: CGFloat = 18
    static let rowHeight: CGFloat = 46

    private static let valley: [CGFloat] = [5, 3]
    private static let mountain: [CGFloat] = [6, 2.5, 1.5, 2.5]

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            for segment in row.upper {
                stroke(segment, from: CGPoint(x: x(segment.from), y: 0), to: CGPoint(x: x(segment.to), y: mid),
                       color: Washi.lane(segment.from), lane: segment.from, in: &context)
            }
            for segment in row.lower {
                // Une lignée qui rejoint un autre couloir garde l'apparence de son rabat ;
                // l'arête d'un merge prend celle du rabat emboîté.
                let owner = segment.style == .interlock ? segment.to : segment.from
                stroke(segment, from: CGPoint(x: x(segment.from), y: mid), to: CGPoint(x: x(segment.to), y: size.height),
                       color: Washi.lane(owner), lane: owner, in: &context)
            }
            drawNode(at: CGPoint(x: x(row.lane), y: mid), in: &context)
        }
        .frame(width: CGFloat(max(row.laneCount, 1)) * Self.laneWidth + 6, height: Self.rowHeight)
        .accessibilityHidden(true)
    }

    private func x(_ lane: Int) -> CGFloat {
        CGFloat(lane) * Self.laneWidth + Self.laneWidth / 2 + 3
    }

    private func stroke(_ segment: FoldSegment, from start: CGPoint, to end: CGPoint, color: Color, lane: Int, in context: inout GraphicsContext) {
        var path = Path()
        path.move(to: start)
        if start.x == end.x {
            path.addLine(to: end)
        } else {
            let middle = (start.y + end.y) / 2
            path.addCurve(to: end, control1: CGPoint(x: start.x, y: middle), control2: CGPoint(x: end.x, y: middle))
        }
        let dash: [CGFloat] = switch segment.style {
        case .interlock: Self.mountain
        case .lineage: lane == 0 ? [] : Self.valley
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: dash))
    }

    private func drawNode(at center: CGPoint, in context: inout GraphicsContext) {
        let color = Washi.lane(row.lane)
        let radius: CGFloat = row.crease.kind == .merge ? 6 : 5
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        let shape: Path = switch row.crease.kind {
        case .merge:
            // Losange : deux rabats emboîtés.
            Path { path in
                path.move(to: CGPoint(x: center.x, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: center.y))
                path.addLine(to: CGPoint(x: center.x, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: center.y))
                path.closeSubpath()
            }
        case .root:
            // Carré : la feuille d'origine.
            Path(rect.insetBy(dx: 0.5, dy: 0.5))
        default:
            Path(ellipseIn: rect)
        }

        if isSelected {
            context.stroke(shape, with: .color(.accentColor.opacity(0.35)), lineWidth: 6)
        }
        switch row.crease.kind {
        case .revert, .restore, .rollback:
            context.fill(shape, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(shape, with: .color(color), lineWidth: 1.8)
        default:
            context.fill(shape, with: .color(color))
        }
    }
}
