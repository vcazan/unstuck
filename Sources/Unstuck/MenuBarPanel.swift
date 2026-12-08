import AppKit
import Observation
import SwiftUI

/// The menu bar icon and the panel it opens. This replaces SwiftUI's MenuBarExtra, whose window grows
/// with its content but never shrinks back: after a few stacked cards the panel stayed taller than the
/// screen with the content floating in the middle. Here the window is always as tall as its content.
@MainActor
final class MenuBarPanel: NSObject, NSWindowDelegate {
    static let shared = MenuBarPanel()

    private(set) var isOpen = false
    private var item: NSStatusItem?
    private var contentSize: CGSize?
    private var lastClosed = Date.distantPast
    private var clickWatcher: Any?
    private lazy var host = NSHostingView(rootView: PanelRoot(monitor: .shared) { [weak self] size in self?.contentChanged(size) })
    private(set) lazy var window: NSPanel = makePanel()

    private static let gap: CGFloat = 2
    private static let margin: CGFloat = 8
    private static let settle = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        showIcon()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuBarPanel.shared.close() }
        }
    }

    private func showIcon() {
        withObservationTracking {
            let image = NSImage(systemSymbolName: Monitor.shared.menuSymbol, accessibilityDescription: "Unstuck")
            image?.isTemplate = true
            item?.button?.image = image
        } onChange: {
            Task { @MainActor in MenuBarPanel.shared.showIcon() }
        }
    }

    @objc private func toggle() {
        // Clicking the icon while open can take key focus from the panel first, which already closed it.
        if isOpen { close() } else if Date().timeIntervalSince(lastClosed) > 0.3 { open() }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let panel = window
        panel.setFrame(frame(for: contentSize ?? host.fittingSize), display: false)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = Self.settle
            panel.animator().alphaValue = 1
        }
        item?.button?.highlight(true)
        clickWatcher = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { MenuBarPanel.shared.close() }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        lastClosed = Date()
        if let clickWatcher { NSEvent.removeMonitor(clickWatcher) }
        clickWatcher = nil
        item?.button?.highlight(false)
        let panel = window
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                if !MenuBarPanel.shared.isOpen { panel.orderOut(nil) }
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    /// Tallest the panel can be: from just under the menu bar down to the Dock.
    var maxHeight: CGFloat {
        let anchor = iconFrame
        let visible = (item?.button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        return max(200, anchor.minY - Self.gap - visible.minY - Self.margin)
    }

    private var iconFrame: NSRect {
        guard let button = item?.button, let buttonWindow = button.window else {
            let screen = NSScreen.main?.frame ?? .zero
            return NSRect(x: screen.maxX - 200, y: screen.maxY - 24, width: 24, height: 24)
        }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func frame(for size: CGSize) -> NSRect {
        let anchor = iconFrame
        let height = min(size.height, maxHeight)
        var x = anchor.minX
        if let visible = (item?.button?.window?.screen ?? NSScreen.main)?.visibleFrame {
            x = min(max(x, visible.minX + Self.margin), visible.maxX - size.width - Self.margin)
        }
        return NSRect(x: x, y: anchor.minY - Self.gap - height, width: size.width, height: height)
    }

    private func contentChanged(_ size: CGSize) {
        guard size.height > 0, size != contentSize else { return }
        contentSize = size
        guard isOpen else { return }
        let target = frame(for: size)
        guard target != window.frame else { return }
        let panel = window
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = Self.settle
            panel.animator().setFrame(target, display: true)
        } completionHandler: {
            MainActor.assumeIsolated { panel.invalidateShadow() }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 356, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.delegate = self
        panel.onEscape = { MenuBarPanel.shared.close() }

        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 16
            glass.contentView = host
            panel.contentView = glass
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 12
            material.layer?.masksToBounds = true
            host.frame = material.bounds
            material.addSubview(host)
            panel.contentView = material
        }
        return panel
    }
}

/// Borderless panels can't become key by default, and the panel needs key focus for its buttons and Esc.
private final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Scrolls only when the content is taller than the space under the menu bar, and reports the
/// content's natural size so the window can match it.
struct PanelRoot: View {
    let monitor: Monitor
    let sizeChanged: (CGSize) -> Void

    var body: some View {
        ScrollView(.vertical) {
            PanelView(monitor: monitor)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { sizeChanged($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
