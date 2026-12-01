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
    var fold: CGFloat = 22
    var back: Color = Kami.sheetBack
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background {
                ZStack {
                    DogEarShape(fold: fold)
                        .fill(Kami.sheet)
                        // Lumière venant du haut à gauche : ombre portée courte vers le bas à droite.
                        .shadow(color: .black.opacity(0.10), radius: 0.5, x: 1, y: 1.5)
                        .shadow(color: .black.opacity(0.06), radius: 10, x: 4, y: 8)
                    DogEarFlap(fold: fold)
                        .fill(back)
                        .shadow(color: .black.opacity(0.12), radius: 1.5, x: -1, y: 1.5)
                }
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

/// Bandeau de papier coloré : deux facettes séparées par un pli en diagonale à droite.
struct PaperStrip: View {
    let paper: Kami.Paper

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack(alignment: .topLeading) {
                Rectangle().fill(paper.face)
                Path { path in
                    path.move(to: CGPoint(x: width - height * 0.9, y: 0))
                    path.addLine(to: CGPoint(x: width, y: 0))
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.addLine(to: CGPoint(x: width - height * 0.35, y: height))
                    path.closeSubpath()
                }
                .fill(paper.shade)
            }
        }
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

/// Bouton en papier : se tasse quand on appuie, comme une feuille qu'on presse sur la planche.
struct PaperButtonStyle: ButtonStyle {
    enum Prominence { case plain, filled(Kami.Paper) }
    var prominence: Prominence = .plain

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(Kami.font(12.5, .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background {
                switch prominence {
                case .plain:
                    Rectangle().fill(Kami.sheet)
                        .overlay(Rectangle().strokeBorder(Kami.crease))
                case .filled(let paper):
                    PaperStrip(paper: paper)
                }
            }
            .shadow(color: .black.opacity(pressed ? 0 : 0.10), radius: 0.5, x: 0.5, y: pressed ? 0 : 1.5)
            .offset(y: pressed ? 1 : 0)
            .animation(.easeOut(duration: 0.08), value: pressed)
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
            .background(configuration.isPressed ? Kami.sheetBack : .clear)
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
            .background(Kami.sheet)
            .overlay(Rectangle().strokeBorder(Kami.crease))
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
