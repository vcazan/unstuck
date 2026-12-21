import SwiftUI

/// Renders the panel with sample content, for checking the design without clicking through the menu bar.
/// `Unstuck --snapshot out.png` draws a light and dark contact sheet; `Unstuck --screenshots dir` writes
/// each sample on its own with a clear background, which is what the README and the website use.
@MainActor
enum Snapshot {
    enum Sample: String, CaseIterable {
        case busy, calm, loop, memory
    }

    static func run(to path: String) {
        _ = NSApplication.shared
        let gap = 48
        var rows: [[CGImage]] = []
        for sample in Sample.allCases {
            Monitor.shared.load(sample)
            rows.append([ColorScheme.light, .dark].compactMap { render(panel($0, background: true), appearance: $0) })
        }
        let width = rows.map { $0.reduce(gap) { $0 + $1.width + gap } }.max() ?? 0
        let height = rows.reduce(gap) { $0 + ($1.map(\.height).max() ?? 0) + gap }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 0.55, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var top = height - gap
        for row in rows {
            var left = gap
            for image in row {
                context.draw(image, in: CGRect(x: left, y: top - image.height, width: image.width, height: image.height))
                left += image.width + gap
            }
            top -= (row.map(\.height).max() ?? 0) + gap
        }
        if let sheet = context.makeImage() { write(sheet, to: path) }
    }

    static func export(to directory: String) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for sample in Sample.allCases {
            Monitor.shared.load(sample)
            for scheme in [ColorScheme.light, .dark] {
                let name = "panel-\(sample.rawValue)-\(scheme == .dark ? "dark" : "light").png"
                if let image = render(panel(scheme, background: false), appearance: scheme) {
                    write(image, to: (directory as NSString).appendingPathComponent(name))
                }
            }
        }
    }

    private static func panel(_ scheme: ColorScheme, background: Bool) -> some View {
        PanelView(monitor: .shared)
            .background(background ? Color(white: scheme == .dark ? 0.17 : 0.97) : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .environment(\.colorScheme, scheme)
    }

    /// Draws the view at 2×, whatever the displays are, then converts it to 8-bit sRGB (`ImageRenderer`
    /// can return HDR pixels). Secondary text takes its color from the app's appearance rather than the
    /// SwiftUI environment, so the app switches appearance along with the view.
    private static func render(_ view: some View, appearance scheme: ColorScheme) -> CGImage? {
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let drawn = renderer.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height))
        return context.makeImage()
    }

    private static func write(_ image: CGImage, to path: String) {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("could not render \(path)")
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}

extension Monitor {
    func load(_ sample: Snapshot.Sample) {
        let safari = NSWorkspace.shared.icon(forFile: "/Applications/Safari.app")
        let minutes = stuckMinutes
        let preview = Handled(date: Date().addingTimeInterval(-12 * 60), title: "Quit Preview",
                              detail: "Maxed out a CPU core for \(minutes)+ min · opening scan-archive.pdf (2.1 GB) · 3 h of CPU time used")
        switch sample {
        case .busy:
            replaceForSnapshot(
                issues: [
                    Issue(id: "sample-helper", kind: .stuckHelper, pid: 0, name: "Safari Web Content",
                          title: "Something in Safari is hogging the CPU",
                          detail: "Safari Web Content has maxed out a core for \(minutes)+ min. Ending just that process leaves the rest of Safari running.",
                          actionLabel: "End process", icon: safari),
                ],
                notes: [
                    Note(id: "spotlight", symbol: "magnifyingglass", warning: false, title: "Spotlight is indexing",
                         detail: "Normal after a restart or lots of new files. It settles on its own."),
                ],
                handled: [preview], cpu: 47, memory: 58, own: 0.008)
        case .calm:
            replaceForSnapshot(
                issues: [], notes: [],
                handled: [
                    preview,
                    Handled(date: Date().addingTimeInterval(-26 * 3_600), title: "Ended Safari Web Content",
                            detail: "Something in Safari is hogging the CPU"),
                ],
                cpu: 9, memory: 64, own: 0.008)
        case .loop:
            replaceForSnapshot(
                issues: [],
                notes: [
                    Note(id: "storm", symbol: "arrow.triangle.2.circlepath", warning: true, title: "bash keeps launching osascript",
                         detail: "About 60 times a minute, costing 8% of a core. Meanwhile coreaudiod is at 24%. /bin/bash ~/bin/now-playing.sh"),
                    Note(id: "memory", symbol: "memorychip", warning: true, title: "Memory is tight",
                         detail: "21 GB is in swap. Biggest users: Xcode 19 GB, Safari 8.4 GB, Docker 6.2 GB."),
                ],
                handled: [preview], cpu: 63, memory: 22, own: 0.008, swap: 21)
        case .memory:
            replaceForSnapshot(
                issues: [
                    Issue(id: "sample-idle", kind: .idleHog, pid: 0, name: "Next.js dev server for storefront",
                          title: "Next.js dev server for storefront is sitting on 33 GB",
                          detail: "Idle, and mostly pushed out to swap. Serving port 3000, started Dec 9 from Cursor in ~/Code/storefront. Stopping it frees the memory, and you can start it again anytime.",
                          actionLabel: "Stop", icon: nil),
                ],
                notes: [
                    Note(id: "memory", symbol: "memorychip", warning: true, title: "Memory is tight",
                         detail: "41 GB is in swap and only 14 GB of disk is left. Biggest users: next-server 33 GB, Cursor 22 GB, Docker 9.1 GB."),
                ],
                handled: [
                    Handled(date: Date().addingTimeInterval(-9 * 60), title: "Unloaded 6 Cursor tabs",
                            detail: "Dev servers on ports 5173 and 5174 had stopped. Tabs stay open."),
                    Handled(date: Date().addingTimeInterval(-3 * 3_600), title: "Restarted the notifications service",
                            detail: "usernoted was stuck using a full core. macOS started it again."),
                ],
                cpu: 31, memory: 41, own: 0.008, swap: 41)
        }
        notificationsAllowed = true
    }
}
