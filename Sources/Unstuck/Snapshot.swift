import SwiftUI

/// `Unstuck --snapshot out.png`: renders the panel with sample content in light and dark,
/// for checking the design without clicking through the menu bar.
@MainActor
enum Snapshot {
    static func run(to path: String) {
        _ = NSApplication.shared
        let monitor = Monitor.shared
        func panel(_ scheme: ColorScheme) -> some View {
            PanelView(monitor: monitor)
                .background(scheme == .dark ? Color(white: 0.17) : Color(white: 0.97))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.colorScheme, scheme)
        }
        var rows: [NSImage] = []
        for busy in [true, false] {
            monitor.loadSample(busy: busy)
            let sheet = HStack(alignment: .top, spacing: 24) {
                panel(.light)
                panel(.dark)
            }
            .padding(24)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            if let image = renderer.nsImage { rows.append(image) }
        }
        let width = rows.map(\.size.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.size.height }
        let output = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            NSColor(white: 0.55, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            var y: CGFloat = 0
            for row in rows {
                row.draw(in: NSRect(x: 0, y: y, width: row.size.width, height: row.size.height))
                y += row.size.height
            }
            return true
        }
        guard let tiff = output.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            print("could not render")
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}

extension Monitor {
    func loadSample(busy: Bool) {
        let icon = { (path: String) in NSWorkspace.shared.icon(forFile: path) }
        replaceForSnapshot(
            issues: busy ? [
                Issue(id: "sample-app", kind: .stuckApp, pid: 0, name: "Microsoft Teams",
                      title: "Microsoft Teams is hogging the CPU",
                      detail: "Maxed out a CPU core for 20+ min · 3 h of CPU time used",
                      actionLabel: "Quit", icon: icon("/Applications/Microsoft Teams.app")),
            ] : [],
            notes: busy ? [
                Note(id: "docker", symbol: "shippingbox", warning: false, title: "Docker is busy",
                     detail: "Building images or starting containers (4.2 cores). Temporary, and I'm not touching it."),
                Note(id: "displaylink", symbol: "display.2", warning: true, title: "External monitors may stutter",
                     detail: "They run through DisplayLink, which draws them in software, so they lag when the Mac is this busy."),
            ] : [],
            handled: [
                Handled(date: Date().addingTimeInterval(-420), title: "Quit TextEdit",
                        detail: "Maxed out a CPU core for 20+ min · opening bodyfile.txt (5.37 GB) · 16 h of CPU time used"),
            ],
            cpu: busy ? 41 : 9, memory: busy ? 68 : 76)
        notificationsAllowed = busy
    }
}
