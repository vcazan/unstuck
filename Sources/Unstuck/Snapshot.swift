import SwiftUI

/// Renders the panel with sample content, for checking the design without clicking through the menu bar.
/// `Unstuck --snapshot out.png` draws a light and dark contact sheet; `Unstuck --screenshots dir` writes
/// each sample on its own with a clear background, which is what the README and the website use.
@MainActor
enum Snapshot {
    enum Sample: String, CaseIterable {
        case busy, calm, loop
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

    /// Draws the view the way the panel does, in an offscreen window, then converts it to 8-bit sRGB.
    /// `ImageRenderer` isn't used: it can return HDR pixels, and when its color scheme differs from the
    /// system's it draws some secondary text in the other scheme's color.
    private static func render(_ view: some View, appearance scheme: ColorScheme) -> CGImage? {
        let host = NSHostingView(rootView: view)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.appearance = appearance
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let drawn = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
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
                    Note(id: "memory", symbol: "memorychip", warning: true, title: "Memory is running low (9% free)",
                         detail: "Biggest users: Xcode 9.2 GB, Safari 4.1 GB, Docker 3.8 GB."),
                ],
                handled: [preview], cpu: 63, memory: 9, own: 0.008)
        }
        notificationsAllowed = true
    }
}
