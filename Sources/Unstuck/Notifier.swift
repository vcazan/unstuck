import UserNotifications

enum Notifier {
    /// Notifications need a bundle; a bare `swift run` binary has none.
    private static var enabled: Bool { Bundle.main.bundleIdentifier != nil }

    static func setUp(delegate: UNUserNotificationCenterDelegate) {
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        let leave = UNNotificationAction(identifier: "leave", title: "Leave it")
        func category(_ id: String, _ title: String) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id,
                                   actions: [UNNotificationAction(identifier: "act", title: title, options: [.destructive]), leave],
                                   intentIdentifiers: [])
        }
        center.setNotificationCategories([category("quit", "Quit"), category("end", "End process"), category("force", "Force Quit"),
                                          category("stop", "Stop"), category("restart", "Restart")])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Monitor.log("notifications \(granted ? "allowed" : "not allowed")\(error.map { " (\($0.localizedDescription))" } ?? "")")
            refreshStatus()
        }
    }

    static func refreshStatus() {
        guard enabled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            Task { @MainActor in Monitor.shared.notificationsAllowed = allowed }
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id="
        + (Bundle.main.bundleIdentifier ?? "com.vcazan.unstuck"))!

    @MainActor
    static func ask(_ issue: Monitor.Issue) {
        post(title: issue.title, body: issue.detail, category: issue.kind.category, issueID: issue.id)
    }

    static func tell(title: String, body: String) {
        post(title: title, body: body, category: nil, issueID: nil)
    }

    private static func post(title: String, body: String, category: String?, issueID: String?) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        if let issueID { content.userInfo = ["issue": issueID] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            if let error { Monitor.log("notification not shown: \(error.localizedDescription)") }
        }
    }
}
