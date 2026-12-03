import AppKit
import SwiftUI

/// Outil de développement : si `ORIGAMI_SNAPSHOT=<chemin.png>` est défini, l'app enregistre
/// sa fenêtre principale en PNG puis se ferme. Ne demande pas l'autorisation d'enregistrement d'écran.
enum WindowSnapshot {
    @MainActor
    static func scheduleIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT"] else { return }
        let delay = Double(ProcessInfo.processInfo.environment["ORIGAMI_SNAPSHOT_DELAY"] ?? "") ?? 2.5
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                capture(to: path)
                exit(0)
            }
        }
    }

    /// Rendu SwiftUI pur d'une vue (utile pour les vues que le rendu de fenêtre ne capture pas).
    @MainActor
    static func render<Content: View>(_ content: Content, to path: String) {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    private static func capture(to path: String) {
        let windows = NSApplication.shared.windows.filter(\.isVisible)
        // Fenêtre active d'abord : les Réglages ouverts par ORIGAMI_SETTINGS_PANE passent devant la fenêtre principale.
        guard let window = windows.first(where: { $0.attachedSheet != nil }) ?? windows.first(where: \.isKeyWindow)
                ?? windows.first(where: \.isMainWindow) ?? windows.first,
              let view = window.contentView?.superview ?? window.contentView
        else { return }

        // Capture de la fenêtre par CoreGraphics (sa propre fenêtre : aucune autorisation requise).
        // Elle rend fidèlement les listes et les vues défilantes, que le rendu des calques ignore.
        if window.attachedSheet == nil, let image = windowImage(window) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return
        }

        var images = [(view, view.bounds)]
        if let sheet = window.attachedSheet, let sheetView = sheet.contentView {
            images.append((sheetView, sheetView.bounds))
        }
        for (index, (view, bounds)) in images.enumerated() {
            let target = index == 0 ? path : path.replacingOccurrences(of: ".png", with: "-sheet.png")
            try? render(view, bounds: bounds)?.write(to: URL(fileURLWithPath: target))
        }
    }

    /// `CGWindowListCreateImage` est marqué indisponible dans le SDK récent mais existe toujours :
    /// on le résout dynamiquement, et on se replie sur le rendu des calques s'il manque.
    @MainActor
    private static func windowImage(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // kCGWindowListOptionIncludingWindow = 1 << 3 ; kCGWindowImageBoundsIgnoreFraming = 1 << 0.
        return capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
    }

    /// Rendu par les calques (inclut les vues défilantes), avec repli sur `cacheDisplay`.
    @MainActor
    private static func render(_ view: NSView, bounds: NSRect) -> Data? {
        let scale = view.window?.backingScaleFactor ?? 2
        guard let layer = view.layer,
              let context = CGContext(
                  data: nil,
                  width: Int(bounds.width * scale),
                  height: Int(bounds.height * scale),
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            guard let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
            view.cacheDisplay(in: bounds, to: representation)
            return representation.representation(using: .png, properties: [:])
        }
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(CGRect(origin: .zero, size: CGSize(width: bounds.width * scale, height: bounds.height * scale)))
        context.scaleBy(x: scale, y: scale)
        if view.isFlipped {
            // Une vue à repère inversé (origine en haut) doit être retournée pour l'image.
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
