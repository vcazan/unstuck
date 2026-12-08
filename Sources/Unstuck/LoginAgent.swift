import AppKit

/// Unstuck runs as a per-user launch agent, so it starts at login and comes back if it crashes.
/// Opening the app from anywhere else (Finder, a fresh download, `open`) writes that agent, hands
/// over to it and quits. Opening it again while it's running shows the panel, or restarts it first
/// if a newer copy has replaced it on disk.
@MainActor
enum LoginAgent {
    private static var label: String { Bundle.main.bundleIdentifier ?? "com.vcazan.unstuck" }
    private static var showPanel: Notification.Name { Notification.Name("\(label).show-panel") }
    private static let showPanelOnStart = "showPanelOnStart"
    private static var launchStamp: String?
    private static var isAgent: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    /// Whether this process should go on to run Unstuck. When it returns false it has handed over,
    /// or told the person what to do, and the caller should quit.
    static func takeOver() -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return true }
        if isAgent { return true }
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            askToMove()
            return false
        }
        if let running = otherInstance(), running.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL {
            DistributedNotificationCenter.default().postNotificationName(showPanel, object: nil, deliverImmediately: true)
            return false
        }
        UserDefaults.standard.set(true, forKey: showPanelOnStart)
        UserDefaults.standard.synchronize()
        if install() { return false }
        UserDefaults.standard.removeObject(forKey: showPanelOnStart)
        return true
    }

    /// Answers anyone opening the app while it's running, and shows the panel once after an install.
    static func listen() {
        launchStamp = executableStamp()
        DistributedNotificationCenter.default().addObserver(forName: showPanel, object: nil, queue: .main) { _ in
            // The copy that asked is still quitting; open too soon and the app that comes forward
            // after it takes key focus, which closes the panel again.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                reopened()
            }
        }
        guard UserDefaults.standard.bool(forKey: showPanelOnStart) else { return }
        UserDefaults.standard.removeObject(forKey: showPanelOnStart)
        Task {
            try? await Task.sleep(for: .seconds(1))
            MenuBarPanel.shared.open()
        }
    }

    /// Someone opened the app while it's running. macOS reuses the running copy rather than starting
    /// the one on disk, so after an update this is where the new version gets a chance to run.
    static func reopened() {
        if isAgent, let stamp = executableStamp(), stamp != launchStamp {
            UserDefaults.standard.set(true, forKey: showPanelOnStart)
            UserDefaults.standard.synchronize()
            Monitor.log("a new copy replaced this one on disk; restarting into it")
            if launchctl("kickstart", "-k", "gui/\(getuid())/\(label)") == 0 { return }
            UserDefaults.standard.removeObject(forKey: showPanelOnStart)
        }
        MenuBarPanel.shared.open()
    }

    private static func otherInstance() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: label)
            .first { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    /// Changes when the executable is replaced, whatever dates the new copy carries.
    private static func executableStamp() -> String? {
        guard let path = Bundle.main.executablePath else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino):\(info.st_mtimespec.tv_sec)"
    }

    /// Writes ~/Library/LaunchAgents/<label>.plist for this copy of the app and starts it through launchd.
    private static func install() -> Bool {
        guard let program = Bundle.main.executablePath else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let agents = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let plist = agents.appendingPathComponent("\(label).plist")
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [program],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "StandardErrorPath": home.appendingPathComponent("Library/Logs/Unstuck.log").path,
        ]
        do {
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist, options: .atomic)
        } catch {
            Monitor.log("couldn't write \(plist.path): \(error.localizedDescription)")
            return false
        }
        let domain = "gui/\(getuid())"
        launchctl("bootout", "\(domain)/\(label)")
        // bootout returns before the old copy is fully gone, and bootstrap fails until it is.
        for _ in 0..<20 {
            if launchctl("bootstrap", domain, plist.path) == 0 { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        Monitor.log("couldn't start the login agent; running without it")
        return false
    }

    @discardableResult
    private static func launchctl(_ arguments: String...) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return -1 }
        task.waitUntilExit()
        return task.terminationStatus
    }

    private static func askToMove() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move Unstuck to Applications"
        alert.informativeText = "macOS is running it from a temporary copy, so it can't start at login from here. "
            + "Drag Unstuck into your Applications folder, then open it from there."
        alert.runModal()
    }
}
