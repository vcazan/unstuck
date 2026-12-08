import Foundation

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

    /// Never quit and never nagged about: dev tools, terminals, Docker and the desktop itself.
    /// Helpers that run as apps of their own extend these IDs (`com.microsoft.VSCode.helper`) and count too.
    private static let protectedApps: Set<String> = [
        "com.todesktop.230313mzl4w4u92", // Cursor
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
