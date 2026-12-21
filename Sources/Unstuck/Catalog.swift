import AppKit

/// Which running app each process belongs to.
struct AppIndex {
    private let byPid: [pid_t: NSRunningApplication]
    private let byPath: [String: NSRunningApplication]

    init(_ apps: [NSRunningApplication] = NSWorkspace.shared.runningApplications) {
        byPid = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        byPath = Dictionary(apps.compactMap { app in app.bundleURL.map { ($0.path, app) } },
                            uniquingKeysWith: { first, _ in first })
    }

    /// Helpers nested in an app's bundle are listed as apps of their own, sometimes without a bundle
    /// ID (Cursor's extension host runs from "Cursor Helper (Plugin).app"), so the outer bundle decides.
    func owner(of row: ProcRow) -> NSRunningApplication? {
        let path = row.path.hasPrefix("/") ? row.path : Probe.executablePath(pid: row.pid) ?? row.path
        return Catalog.bundlePath(of: path).flatMap { byPath[$0] } ?? byPid[row.pid]
    }
}

enum Catalog {
    /// Apps with no business keeping a CPU core busy for long. When one does for the whole
    /// stuck window and isn't the frontmost app, Unstuck quits it without asking.
    static let simpleApps: Set<String> = [
        "com.apple.TextEdit", "com.apple.Preview", "com.apple.Notes", "com.apple.Stickies",
        "com.apple.calculator", "com.apple.iCal", "com.apple.AddressBook", "com.apple.reminders",
        "com.apple.FontBook", "com.apple.Dictionary", "com.apple.systempreferences",
        "com.apple.ActivityMonitor", "com.apple.Console", "com.apple.Maps", "com.apple.weather",
        "com.apple.news", "com.apple.stocks", "com.apple.Home", "com.apple.freeform",
        "com.apple.clock", "com.apple.PhotoBooth", "com.apple.Passwords",
    ]

    static let cursorID = "com.todesktop.230313mzl4w4u92"
    /// Docker's VM, and UTM's and others built on Apple's Virtualization framework. macOS lists each as an
    /// app ("Virtual Machine Service for Docker"); quitting one takes down everything running inside it.
    static let virtualMachineID = "com.apple.Virtualization.VirtualMachine"

    /// Never quit and never nagged about: dev tools, terminals, Docker, virtual machines and the desktop itself.
    /// Helpers that run as apps of their own extend these IDs (`com.microsoft.VSCode.helper`) and count too.
    private static let protectedApps: Set<String> = [
        cursorID, virtualMachineID,
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.docker.docker", "com.electron.dockerdesktop",
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.loginwindow", "com.apple.WindowManager", "com.apple.Spotlight", "com.vcazan.unstuck",
    ]
    private static let protectedPrefixes = ["com.jetbrains.", "com.docker.", "com.apple.dt."]

    static func isProtected(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return protectedPrefixes.contains(where: { bundleID.hasPrefix($0) })
            || protectedApps.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") })
    }

    /// Looked through when working out which program is really doing the launching.
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "login"]

    /// What dev servers are started through. Stopping a server stops these above it too, so the
    /// launcher can't start it again; anything else (a shell, tmux, an app) ends the walk.
    private static let devLaunchers = ["node", "npm", "npx", "pnpm", "yarn", "bun", "deno", "next", "vite", "turbo", "tsx", "nodemon"]

    static func isDevLauncher(_ name: String) -> Bool {
        devLaunchers.contains { name == $0 || name.hasPrefix($0 + " ") || name.hasPrefix($0 + "-") }
    }

    /// macOS background services that launchd starts straight back up, so ending a stuck one loses nothing.
    static let restartableServices: [String: String] = [
        "usernoted": "the notifications service",
        "NotificationCenter": "Notification Center",
        "CalendarAgent": "the Calendar service",
        "remindd": "the Reminders service",
    ]

    /// Part of macOS rather than something you installed.
    static func isSystem(_ path: String) -> Bool {
        path.hasPrefix("/System/") || path.hasPrefix("/bin/") || path.hasPrefix("/sbin/")
            || (path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/"))
    }

    /// System services that every launch of a script or helper can wake up.
    static let launchSensitive: Set<String> = [
        "coreaudiod", "mediaremoted", "System Events", "tccd", "syspolicyd", "trustd",
    ]

    static let spotlight: Set<String> = [
        "mds", "mds_stores", "mdworker", "mdworker_shared", "mdsync", "mdbulkimport",
        "corespotlightd", "spotlightknowledged",
    ]

    /// The outermost `.app` a binary lives in, so a helper maps to the app that owns it.
    static func bundlePath(of path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    static func appName(of path: String) -> String? {
        bundlePath(of: path).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
    }
}
