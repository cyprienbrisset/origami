import AppKit
import OrigamiDomain
import SwiftUI

/// Direction artistique « Kami » : les couleurs d'un carnet de papier origami.
/// Chaque branche est une feuille de couleur unie ; l'interface est une planche
/// sur laquelle on pose des feuilles blanches.
enum Kami {
    // MARK: Surfaces

    /// La planche de travail (fond de fenêtre).
    static let board = dynamic(light: 0xE7E8E3, dark: 0x17191D)
    /// Une feuille blanche posée sur la planche.
    static let sheet = dynamic(light: 0xFAFAF7, dark: 0x23262C)
    /// Revers d'une feuille blanche (coin corné).
    static let sheetBack = dynamic(light: 0xE2E3DD, dark: 0x30343B)
    /// Filet de pli entre deux zones.
    static let crease = dynamic(light: 0xCDCFC8, dark: 0x363A41)
    static let ink = dynamic(light: 0x1E2126, dark: 0xECEDEA)
    static let inkSoft = dynamic(light: 0x5B6169, dark: 0xA2A8AF)
    static let inkFaint = dynamic(light: 0x8C9198, dark: 0x6F757D)
    /// Texte posé sur une feuille de couleur : blanc en clair, encre de la planche en sombre.
    static let onPaper = dynamic(light: 0xFFFFFF, dark: 0x15171B)

    // MARK: Feuilles de couleur

    struct Paper {
        let name: String
        /// Recto, face éclairée.
        let face: Color
        /// Facette dans l'ombre du pli.
        let shade: Color
        /// Texte posé sur cette feuille (contraste suffisant sur les papiers clairs).
        var text: Color = Kami.onPaper
    }

    static let papers: [Paper] = [
        paper("kon", 0x2A4D9E, 0x223F84, dark: 0x7E9DE0, 0x6683C4),        // indigo
        paper("wakatake", 0x3F8F4E, 0x337540, dark: 0x7CC58A, 0x64A972),   // bambou
        paper("yamabuki", 0xD39A12, 0xB2810C, dark: 0xF0C35A, 0xD4A743, text: darkInk),   // or
        paper("momo", 0xD2577E, 0xB24467, dark: 0xF08DAD, 0xD47394),       // pêche
        paper("sora", 0x2C8FC9, 0x2276A8, dark: 0x6CC0EE, 0x55A4D1),       // ciel
        paper("murasaki", 0x7A4E9E, 0x643E84, dark: 0xB693D6, 0x9A78BB),   // violet
        paper("kaki", 0xDE7A2E, 0xBC6422, dark: 0xF2A469, 0xD68A52, text: darkInk),       // kaki
    ]

    /// Papier gris des commits qui n'appartiennent à aucune branche (atteints par un tag).
    static let nezumi = paper("nezumi", 0x8A9096, 0x737980, dark: 0x8F959C, 0x787E85)

    static func paper(_ index: Int?) -> Paper {
        guard let index else { return nezumi }
        return papers[index % papers.count]
    }

    // MARK: Changements

    static let added = paper(1).face
    static let removed = dynamic(light: 0xC23B2C, dark: 0xF08A7C)
    static let modified = paper(2).face

    // MARK: Typographie (Hiragino Sans, dessinée au Japon, livrée avec macOS)

    static func font(_ size: CGFloat, _ weight: Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.postScriptName, size: size, relativeTo: style)
    }

    static func mono(_ size: CGFloat) -> Font {
        .system(size: size, design: .monospaced)
    }

    enum Weight {
        case light, regular, semibold, bold

        var postScriptName: String {
            switch self {
            case .light: "HiraginoSans-W2"
            case .regular: "HiraginoSans-W3"
            case .semibold: "HiraginoSans-W5"
            case .bold: "HiraginoSans-W6"
            }
        }
    }

    // MARK: Couleurs dynamiques

    /// Encre sombre pour les papiers clairs, dans les deux apparences.
    private static let darkInk = dynamic(light: 0x1E2126, dark: 0x15171B)

    private static func paper(
        _ name: String, _ face: UInt32, _ shade: UInt32, dark darkFace: UInt32, _ darkShade: UInt32, text: Color? = nil
    ) -> Paper {
        Paper(name: name, face: dynamic(light: face, dark: darkFace), shade: dynamic(light: shade, dark: darkShade), text: text ?? onPaper)
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

extension FacetKind {
    var symbol: String {
        switch self {
        case .virtualMachine: "desktopcomputer"
        case .container: "shippingbox"
        case .kubernetesNamespace: "square.dashed"
        case .pod: "circle.hexagongrid"
        case .deployment: "square.stack.3d.up"
        case .statefulSet: "cylinder.split.1x2"
        case .service: "antenna.radiowaves.left.and.right"
        case .ingress: "arrow.down.right.circle"
        case .volume: "externaldrive"
        case .persistentVolumeClaim: "externaldrive.badge.plus"
        case .network: "point.3.connected.trianglepath.dotted"
        case .configuration: "slider.horizontal.3"
        case .secretReference: "key"
        }
    }

    var label: String {
        switch self {
        case .virtualMachine: "Machines virtuelles"
        case .container: "Conteneurs"
        case .kubernetesNamespace: "Namespaces"
        case .pod: "Pods"
        case .deployment: "Deployments"
        case .statefulSet: "StatefulSets"
        case .service: "Services"
        case .ingress: "Ingress"
        case .volume: "Volumes"
        case .persistentVolumeClaim: "PersistentVolumeClaims"
        case .network: "Réseaux"
        case .configuration: "Configurations"
        case .secretReference: "Secrets"
        }
    }
}

extension EnvironmentKind {
    var label: String {
        switch self {
        case .full: "Environnement complet"
        case .kubernetes: "Kubernetes"
        }
    }
}

extension Crease {
    var kindLabel: String? {
        switch kind {
        case .root: "Feuille vierge"
        case .normal: nil
        case .merge: "Merge"
        case .revert: "Annulation"
        case .restore: "Restauration"
        case .rollback: "Rollback"
        }
    }
}
