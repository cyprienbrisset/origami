import AppKit
import OrigamiDomain
import SwiftUI

/// Direction « Sumi-e, l'encre de nuit » : surfaces d'encre, accent or (kin) pour la sélection et
/// l'action principale, couleurs de branches lumineuses, vermillon réservé aux sceaux. Le mode
/// clair reprend la même structure sur un gris neutre.
enum Kami {
    // MARK: Surfaces

    /// Fond de fenêtre.
    static let board = dynamic(light: 0xF4F4F1, dark: 0x131418)
    /// Surface posée sur le fond (détail, cartes).
    static let sheet = dynamic(light: 0xFFFFFF, dark: 0x1A1B20)
    /// Barre latérale : l'encre la plus profonde.
    static let sidebar = dynamic(light: 0xEBEBE7, dark: 0x0E0F12)
    /// Surface en retrait (pression d'un bouton, zones secondaires).
    static let sheetBack = dynamic(light: 0xE6E6E2, dark: 0x24262C)
    /// Filet entre deux zones.
    static let crease = dynamic(light: 0xE0E0DB, dark: 0x26282E)
    static let ink = dynamic(light: 0x1C1D21, dark: 0xE8E6E0)
    static let inkSoft = dynamic(light: 0x55595F, dark: 0xBFC1C7)
    static let inkFaint = dynamic(light: 0x80848B, dark: 0x8D8F96)
    /// Or (kin) : sélection, action principale, commit consulté.
    static let kin = dynamic(light: 0x8C6A1F, dark: 0xD9B66A)
    /// L'or comme « papier » d'un bouton principal (texte d'encre sur or).
    static let kinPaper = Paper(name: "kin", face: kin, shade: kin, text: dynamic(light: 0xFFFFFF, dark: 0x131418))
    /// Vermillon des sceaux (hanko) : réservé aux tampons d'état, jamais aux boutons.
    static let shu = dynamic(light: 0xC23B2C, dark: 0xE8705E)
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

    // MARK: Typographie (police système ; Mincho réservé au sceau et aux titres d'apparat)

    static func font(_ size: CGFloat, _ weight: Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .system(size: size, weight: weight.system)
    }

    /// Mincho (Hiragino Mincho, livré avec macOS) : titres et légendes du rouleau, comme un texte imprimé.
    static func mincho(_ size: CGFloat, bold: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(bold ? "HiraMinProN-W6" : "HiraMinProN-W3", size: size, relativeTo: style)
    }

    /// Titres : police système, légèrement resserrée.
    static func title(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold)
    }

    static func mono(_ size: CGFloat) -> Font {
        .system(size: size, design: .monospaced)
    }

    enum Weight {
        case light, regular, semibold, bold

        var system: Font.Weight {
            switch self {
            case .light: .light
            case .regular: .regular
            case .semibold: .medium
            case .bold: .semibold
            }
        }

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
