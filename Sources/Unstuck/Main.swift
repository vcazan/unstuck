import AppKit
import UserNotifications

@main
enum Main {
    private static let delegate = AppDelegate()

    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--report") {
            let seconds = arguments.indices.contains(flag + 1) ? Double(arguments[flag + 1]) ?? 30 : 30
            Report.run(seconds: seconds)
            return
        }
        if let flag = arguments.firstIndex(of: "--unload-dead-tabs") {
            DevTabs.unloadNow(debuggingPort: arguments.indices.contains(flag + 1) ? Int(arguments[flag + 1]) : nil)
            return
        }
        if let flag = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(flag + 1) {
            MainActor.assumeIsolated { Snapshot.run(to: arguments[flag + 1]) }
            return
        }
        if let flag = arguments.firstIndex(of: "--screenshots"), arguments.indices.contains(flag + 1) {
            MainActor.assumeIsolated { Snapshot.export(to: arguments[flag + 1]) }
            return
        }
        MainActor.assumeIsolated {
            PanelTest.active = arguments.contains("--panel-test")
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.delegate = delegate
            app.run()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if PanelTest.active {
            PanelTest.run()
            return
        }
        guard LoginAgent.takeOver() else { exit(0) }
        MenuBarPanel.shared.install()
        Notifier.setUp(delegate: self)
        Monitor.shared.start()
        LoginAgent.listen()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !PanelTest.active { LoginAgent.reopened() }
        return false
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let issueID = response.notification.request.content.userInfo["issue"] as? String
        let action = response.actionIdentifier
        Task { @MainActor in
            if let issueID { Monitor.shared.respond(issueID: issueID, action: action) }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
