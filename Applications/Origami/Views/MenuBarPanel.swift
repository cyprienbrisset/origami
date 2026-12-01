import AppKit
import OrigamiDomain
import OrigamiEngine
import SwiftUI

/// Panneau de la barre des menus : l'état du moteur et des branches, sans ouvrir la fenêtre.
/// Démarrer ou arrêter une branche, le moteur, ouvrir un port, ouvrir Origami.
struct MenuBarPanel: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    @Environment(EngineController.self) private var controller
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if case .connected = desk.connection {
                if let memory = desk.memory { memoryBar(memory) }
                projects
            } else {
                Text(controller.phase == .starting ? "Démarrage du moteur…" : "Le moteur est arrêté : aucun conteneur ne tourne.")
                    .font(.system(size: 12))
                    .foregroundStyle(Kami.inkSoft)
                    .padding(14)
            }
            Divider()
            footer
        }
        .frame(width: 320)
        .background(Kami.board)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Hanko(glyph: "折", size: 24, tilt: -5, filled: true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Origami").font(Kami.mincho(15, bold: true))
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusText).font(.system(size: 11)).foregroundStyle(Kami.inkSoft)
                }
            }
            Spacer()
            if controller.isBusy {
                ProgressView().controlSize(.small)
            } else if case .connected = desk.connection {
                Button("Arrêter") { Task { await controller.stop(); await desk.connect() } }
                    .buttonStyle(PaperButtonStyle())
                    .help("Arrêter le moteur et tous ses conteneurs")
            } else {
                Button("Démarrer") { Task { await controller.start { await desk.connectIfAvailable() } } }
                    .buttonStyle(PaperButtonStyle(prominence: .filled(Kami.kinPaper)))
            }
        }
        .padding(14)
    }

    private func memoryBar(_ memory: WorkshopMemory) -> some View {
        let total = Double(max(memory.totalBytes, 1))
        let used = min(Double(memory.usedBytes) / total, 1)
        let merged = min(Double(memory.mergedBytes) / total, 1 - used)
        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    Rectangle().fill(Kami.inkFaint).frame(width: proxy.size.width * used)
                    Rectangle().fill(Kami.paper(1).face).frame(width: proxy.size.width * merged)
                    Spacer(minLength: 0)
                }
                .background(Kami.crease)
                .clipShape(Capsule())
            }
            .frame(height: 5)
            HStack {
                Text("\(memory.usedBytes.byteSize) sur \(memory.totalBytes.byteSize)")
                Spacer()
                if memory.mergedBytes > 0 {
                    Text("\(memory.mergedBytes.byteSize) économisés").foregroundStyle(Kami.paper(1).face)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Kami.inkSoft)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Chaque projet et ses branches : celles qui tournent, puis la branche active si elle est arrêtée.
    private var projects: some View {
        VStack(alignment: .leading, spacing: 10) {
            if table.sheets.isEmpty {
                Text("Aucun projet.").font(.system(size: 12)).foregroundStyle(Kami.inkSoft)
            }
            ForEach(table.sheets) { sheet in
                let running = desk.runningFlaps(sheet: sheet.id)
                let flaps = table.flaps(of: sheet).filter { running.contains($0.id) || $0.id == sheet.activeFlapID }
                VStack(alignment: .leading, spacing: 4) {
                    Text(sheet.name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Kami.inkFaint)
                    ForEach(flaps) { flap in
                        BranchLine(sheet: sheet, flap: flap, running: running.contains(flap.id),
                                           asleep: desk.asleepFlaps(sheet: sheet.id).contains(flap.id))
                    }
                }
            }
        }
        .padding(14)
    }

    private var footer: some View {
        HStack {
            Button("Ouvrir Origami") {
                openWindow(id: "main")
                NSApplication.shared.activate()
            }
            Spacer()
            Button("Quitter") { NSApplication.shared.terminate(nil) }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(Kami.inkSoft)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch desk.connection {
        case .connected: Kami.paper(1).face
        case .searching: Kami.paper(2).face
        case .unavailable: Kami.inkFaint
        }
    }

    private var statusText: String {
        switch desk.connection {
        case .connected:
            let count = desk.visibleContainers.filter(\.isRunning).count
            return count == 0 ? "Moteur en marche" : "\(count) conteneur\(count > 1 ? "s" : "") en marche"
        case .searching: return "Recherche du moteur…"
        case .unavailable: return "Moteur arrêté"
        }
    }
}

/// Une branche dans le panneau : pastille, nom, ports ouverts, démarrer ou arrêter.
private struct BranchLine: View {
    @Environment(FoldingTable.self) private var table
    @Environment(EngineDesk.self) private var desk
    @Environment(PressDesk.self) private var press
    let sheet: Sheet
    let flap: Flap
    let running: Bool
    var asleep = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(table.paper(of: flap).face)
                .frame(width: 8, height: 8)
                .shadow(color: table.paper(of: flap).face.opacity(asleep ? 0 : 0.7), radius: 3)
                .opacity(asleep ? 0.4 : 1)
            Text(flap.name).font(.system(size: 12.5, weight: running ? .semibold : .regular)).lineLimit(1)
            if flap.id == sheet.activeFlapID {
                Text("active").font(.system(size: 10)).foregroundStyle(Kami.kin)
            }
            if asleep {
                Text("endormie").font(.system(size: 10)).foregroundStyle(Kami.inkFaint)
            } else if running, let cost = desk.cost(of: flap.id) {
                Text(verbatim: cost.ownBytes.byteSize).font(.system(size: 10)).foregroundStyle(Kami.inkFaint).monospacedDigit()
                    .help("Mémoire propre de la branche")
            }
            Spacer(minLength: 6)
            ForEach(ports, id: \.self) { port in
                PortChip(port: port)
            }
            if press.isBusy(sheet) {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task {
                        if running { await press.stop(flap, in: sheet, table: table, desk: desk) }
                        else { await press.start(flap, in: sheet, table: table, desk: desk) }
                    }
                } label: {
                    Image(systemName: running ? "stop.fill" : "play.fill").font(.system(size: 10))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(running ? Kami.inkSoft : Kami.kin)
                .help(running ? "Arrêter \(flap.name)" : "Démarrer \(flap.name)")
                .accessibilityLabel(running ? "Arrêter \(flap.name)" : "Démarrer \(flap.name)")
            }
        }
    }

    /// Ports publiés sur le Mac par les conteneurs de cette branche (deux au plus).
    private var ports: [OrigamiEngine.PublishedPort] {
        let branch = flap.id.uuidString
        let containers = desk.containers.filter {
            $0.isRunning && $0.labels["dev.origami.sheet"] == sheet.id.uuidString
                && ($0.labels["dev.origami.flaps"] ?? "").contains(branch)
        }
        return Array(containers.flatMap { $0.ports.filter { $0.publicPort != nil } }.prefix(2))
    }
}

/// Icône de la barre des menus : un carré de papier plié en diagonale, en gabarit (s'adapte au thème).
enum MenuBarIcon {
    static let image: NSImage = {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let square = rect.insetBy(dx: 2, dy: 2)
            let outline = NSBezierPath(rect: square)
            outline.lineWidth = 1.4
            NSColor.black.setStroke()
            outline.stroke()
            // Le pli : la moitié haute repliée sur la diagonale.
            let fold = NSBezierPath()
            fold.move(to: NSPoint(x: square.minX, y: square.maxY))
            fold.line(to: NSPoint(x: square.maxX, y: square.maxY))
            fold.line(to: NSPoint(x: square.maxX, y: square.minY))
            fold.close()
            NSColor.black.setFill()
            fold.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
