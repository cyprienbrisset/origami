import AppKit
import OrigamiDomain
import SwiftUI

/// Palette inspirée des papiers washi : une couleur par couloir du graphe.
enum Washi {
    static let ai = dynamic(light: 0x2E4A7D, dark: 0x7D9BD4)       // indigo
    static let matcha = dynamic(light: 0x5E8044, dark: 0x9DBF7E)
    static let kohaku = dynamic(light: 0xB7832A, dark: 0xE0B465)   // ambre
    static let sakura = dynamic(light: 0xA85B73, dark: 0xD98FA6)
    static let nezumi = dynamic(light: 0x5C6B73, dark: 0xA3B1B8)   // gris souris

    static let lanes = [ai, matcha, kohaku, sakura, nezumi]

    static func lane(_ index: Int) -> Color { lanes[index % lanes.count] }

    static let added = dynamic(light: 0x3F7A3A, dark: 0x8CC283)
    static let removed = dynamic(light: 0xA8402F, dark: 0xE38A7A)
    static let modified = kohaku

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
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
