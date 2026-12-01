import OrigamiDomain
import SwiftUI

/// Sceau à l'encre vermillon (hanko) : marque un état (fusionné, protégé, en marche…).
/// Un seul caractère, légèrement de travers, comme un tampon posé à la main.
struct Hanko: View {
    enum Shape { case square, round }

    let glyph: String
    var size: CGFloat = 26
    var shape: Shape = .square
    var tilt: Double = -4
    var filled = false

    var body: some View {
        ZStack {
            switch shape {
            case .square:
                RoundedRectangle(cornerRadius: size * 0.12)
                    .fill(filled ? Kami.shu : .clear)
                RoundedRectangle(cornerRadius: size * 0.12)
                    .strokeBorder(Kami.shu, lineWidth: max(1.5, size * 0.07))
            case .round:
                Circle().fill(filled ? Kami.shu : .clear)
                Circle().strokeBorder(Kami.shu, lineWidth: max(1.5, size * 0.07))
            }
            Text(glyph)
                .font(Kami.mincho(size * 0.56, bold: true))
                .foregroundStyle(filled ? Kami.sheet : Kami.shu)
                .minimumScaleFactor(0.5)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(tilt))
        .opacity(0.92)
        .accessibilityHidden(true)
    }
}

extension Crease {
    /// Sceau d'un commit particulier (merge, annulation…), nil pour un commit ordinaire.
    var seal: String? {
        switch kind {
        case .root: "初"
        case .normal: nil
        case .merge: "合"
        case .revert: "戻"
        case .restore, .rollback: "復"
        }
    }
}
