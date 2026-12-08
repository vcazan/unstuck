import AppKit
import SwiftUI

/// `Unstuck --panel-test`: opens the real menu bar panel, grows and shrinks its content while it's open
/// and while it's closed, and checks the window always matches the content (capped at the screen).
/// It never starts the monitor, so it can't quit anything. Run it through scripts/panel-test.sh,
/// which gives it its own bundle ID; PANEL_TEST_CAPTURE=out.png saves a picture of the open panel.
@MainActor
enum PanelTest {
    static var active = false
    private static var failures = 0

    static func run() {
        let panel = MenuBarPanel.shared
        let monitor = Monitor.shared
        Task { @MainActor in
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            monitor.loadSample(cards: 0)
            panel.install()
            await pause(1)
            panel.open()
            await pause(0.8)
            await check("open, calm")
            monitor.loadSample(cards: 3)
            await pause(1)
            await check("open, 3 cards")
            capture()
            monitor.loadSample(cards: 0)
            await pause(1)
            await check("open, cleared")
            panel.close()
            await pause(0.5)
            monitor.loadSample(cards: 3)
            await pause(0.5)
            monitor.loadSample(cards: 0)
            await pause(0.5)
            panel.open()
            await pause(0.8)
            await check("reopened after cards came and went")
            monitor.loadSample(cards: 12)
            await pause(1)
            await check("open, 12 cards")
            panel.close()
            await pause(0.4)
            print(failures == 0 ? "PASS" : "FAIL: \(failures) step(s) wrong")
            exit(failures == 0 ? 0 : 1)
        }
    }

    /// A click or focus change elsewhere closes the panel, as it should; reopen so the size still gets checked.
    private static func check(_ step: String) async {
        if !MenuBarPanel.shared.isOpen {
            print("  (something outside closed the panel; reopening)")
            MenuBarPanel.shared.open()
            try? await Task.sleep(for: .seconds(0.8))
        }
        let window = MenuBarPanel.shared.window
        let content = NSHostingController(rootView: PanelView(monitor: .shared))
            .sizeThatFits(in: CGSize(width: 356, height: 100_000)).height
        let expected = min(content, MenuBarPanel.shared.maxHeight)
        let visible = window.screen?.visibleFrame ?? .zero
        let fits = abs(window.frame.height - expected) <= 1
        let onScreen = window.frame.minY >= visible.minY - 0.5
        if !(fits && onScreen && window.isVisible) { failures += 1 }
        print("\(step): window \(Int(window.frame.height)) tall, content \(Int(content))"
            + "\(content > expected ? " (scrolls, capped at \(Int(expected)))" : "")"
            + " · \(fits ? "fits" : "WRONG SIZE") · \(onScreen ? "on screen" : "OFF SCREEN") · \(window.isVisible ? "open" : "NOT OPEN")")
    }

    private static func capture() {
        guard let path = ProcessInfo.processInfo.environment["PANEL_TEST_CAPTURE"] else { return }
        let window = MenuBarPanel.shared.window
        guard let image = (OwnWindowCapture() as WindowCapture).image(of: CGWindowID(window.windowNumber)) else {
            print("  capture not allowed")
            return
        }
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? png?.write(to: URL(fileURLWithPath: path))
        print("  captured \(image.width)×\(image.height) to \(path)")
    }
}

/// CGWindowListCreateImage is deprecated, but ScreenCaptureKit asks for Screen Recording permission even
/// to picture our own window. Calling it through a protocol keeps the deprecation warning out of every build.
private protocol WindowCapture {
    func image(of window: CGWindowID) -> CGImage?
}

private struct OwnWindowCapture: WindowCapture {
    @available(macOS, deprecated: 14.0)
    func image(of window: CGWindowID) -> CGImage? {
        CGWindowListCreateImage(.null, .optionIncludingWindow, window, [.boundsIgnoreFraming, .bestResolution])
    }
}

extension Monitor {
    func loadSample(cards: Int) {
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/TextEdit.app")
        replaceForSnapshot(
            issues: (0..<cards).map { index in
                Issue(id: "sample-\(index)", kind: .stuckApp, pid: 0, name: "Sample \(index)",
                      title: "Sample app \(index) is hogging the CPU",
                      detail: "Maxed out a CPU core for 20+ min · 3 h of CPU time used",
                      actionLabel: "Quit", icon: icon)
            },
            notes: cards == 0 ? [] : [
                Note(id: "docker", symbol: "shippingbox", warning: false, title: "Docker is busy",
                     detail: "Building images or starting containers (4.2 cores). Temporary, and I'm not touching it."),
            ],
            handled: [
                Handled(date: Date().addingTimeInterval(-420), title: "Quit TextEdit", detail: "Maxed out a CPU core for 20+ min"),
            ],
            cpu: cards == 0 ? 9 : 41, memory: 76, own: 0.008)
    }
}
