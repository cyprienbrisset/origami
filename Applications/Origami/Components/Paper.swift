import SwiftUI

// MARK: - Feuille à coin corné

/// Rectangle dont le coin supérieur droit est plié vers l'avant.
struct DogEarShape: Shape {
    var fold: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// Le triangle replié du coin corné : on voit le revers de la feuille.
struct DogEarFlap: Shape {
    var fold: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY + fold))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
            path.closeSubpath()
        }
    }
}

/// Feuille blanche posée sur la planche, coin corné de la couleur du revers donné.
struct PaperSheet<Content: View>: View {
    /// Conservés pour compatibilité ; la direction Sumi n'utilise plus de coin corné.
    var fold: CGFloat = 22
    var back: Color = Kami.sheetBack
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Kami.sheet)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Kami.crease, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
            }
    }
}

// MARK: - Carré de papier plié

/// Petit carré de papier origami plié en diagonale : une facette éclairée, une dans l'ombre.
struct FoldedSquare: View {
    let paper: Kami.Paper
    var size: CGFloat = 14

    var body: some View {
        Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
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
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Pastille de couleur d'une branche.
struct PaperStrip: View {
    let paper: Kami.Paper

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(paper.face)
            .accessibilityHidden(true)
    }
}

// MARK: - Patron de pliage en filigrane

/// Patron de la base de la grue (orizuru) : plis vallée en tirets, plis montagne en tiret-point.
struct CreasePatternWatermark: View {
    var color: Color = Kami.ink

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let origin = CGPoint(x: size.width - side, y: size.height - side)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + x * side, y: origin.y + y * side)
            }
            func line(_ a: CGPoint, _ b: CGPoint, mountain: Bool) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(color), style: StrokeStyle(
                    lineWidth: 1,
                    dash: mountain ? [8, 3, 1.5, 3] : [6, 4]
                ))
            }

            let t = tan(CGFloat.pi / 8) // 22,5°
            context.stroke(Path(CGRect(x: origin.x, y: origin.y, width: side, height: side)), with: .color(color), lineWidth: 1)
            // Diagonales (montagne) et médianes (vallée) de la base préliminaire.
            line(point(0, 0), point(1, 1), mountain: true)
            line(point(1, 0), point(0, 1), mountain: true)
            line(point(0.5, 0), point(0.5, 1), mountain: false)
            line(point(0, 0.5), point(1, 0.5), mountain: false)
            // Plis à 22,5° de la base de l'oiseau, depuis chaque coin vers les bords.
            for (cx, cy, dx, dy) in [(0.0, 0.0, 1.0, 1.0), (1.0, 0.0, -1.0, 1.0), (1.0, 1.0, -1.0, -1.0), (0.0, 1.0, 1.0, -1.0)] {
                let corner = point(cx, cy)
                line(corner, point(cx + dx * 0.5, cy + dy * 0.5 * t), mountain: false)
                line(corner, point(cx + dx * 0.5 * t, cy + dy * 0.5), mountain: false)
            }
            // Losange central de la base de l'oiseau.
            var diamond = Path()
            diamond.move(to: point(0.5, 0.5 - 0.5 * t))
            diamond.addLine(to: point(0.5 + 0.5 * t, 0.5))
            diamond.addLine(to: point(0.5, 0.5 + 0.5 * t))
            diamond.addLine(to: point(0.5 - 0.5 * t, 0.5))
            diamond.closeSubpath()
            context.stroke(diamond, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [8, 3, 1.5, 3]))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Boutons

/// Bouton sobre : contour fin, ou rempli de la couleur d'une branche pour l'action principale.
struct PaperButtonStyle: ButtonStyle {
    enum Prominence { case plain, filled(Kami.Paper) }
    var prominence: Prominence = .plain
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .foregroundStyle(foreground)
            .background {
                switch prominence {
                case .plain:
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Kami.sheet)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Kami.crease))
                case .filled(let paper):
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(paper.face)
                }
            }
            .opacity(configuration.isPressed ? 0.75 : (isEnabled ? 1 : 0.5))
    }

    private var foreground: Color {
        if case .filled(let paper) = prominence { return paper.text }
        return Kami.ink
    }
}

/// Bouton d'outil de la barre supérieure : icône seule, aide au survol.
struct ToolButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .labelStyle(.iconOnly)
            .frame(width: 32, height: 28)
            .foregroundStyle(isEnabled ? Kami.ink : Kami.inkFaint)
            .background(configuration.isPressed ? Kami.sheetBack : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
    }
}

// MARK: - Champs

/// Champ de saisie posé sur une feuille : filet fin, pas de cadre système.
struct PaperFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<_Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(Kami.font(13))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Kami.sheet, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Kami.crease))
    }
}

/// Libellé d'un champ de formulaire.
struct FieldLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Kami.font(11.5, .semibold))
            .foregroundStyle(Kami.inkSoft)
    }
}
