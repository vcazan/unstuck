import AppKit
import Observation

@MainActor
@Observable
final class Monitor {
    static let shared = Monitor()

    enum Mood { case calm, busy, needsYou }

    struct Issue: Identifiable, Equatable {
        enum Kind: Int {
            case quitFailed, stuckApp, stuckHelper, spawnStorm

            var category: String {
                switch self {
                case .quitFailed: return "force"
                case .stuckHelper: return "end"
                case .stuckApp, .spawnStorm: return "quit"
                }
            }

            var symbol: String { self == .spawnStorm ? "arrow.triangle.2.circlepath" : "flame" }
        }

        let id: String
        let kind: Kind
        let pid: pid_t
        let name: String
        let title: String
        let detail: String
        let actionLabel: String
        let icon: NSImage?

        static func == (a: Issue, b: Issue) -> Bool {
            a.id == b.id && a.title == b.title && a.detail == b.detail && a.actionLabel == b.actionLabel
        }
    }

    struct Note: Identifiable, Equatable {
        let id: String
        let symbol: String
        let warning: Bool
        let title: String
        let detail: String
    }

    struct Handled: Identifiable, Codable, Equatable {
        var id = UUID()
        let date: Date
        let title: String
        let detail: String
    }

    private(set) var issues: [Issue] = []
    private(set) var notes: [Note] = []
    private(set) var handled: [Handled] = []
    private(set) var cpuPercent = 0
    private(set) var memoryFree = 100
    private(set) var ownCPU = 0.0
    var notificationsAllowed = true

    let stuckMinutes: Int
    let interval: TimeInterval
    @ObservationIgnored private let simpleApps: Set<String>
    @ObservationIgnored private let sampler: Sampler
    @ObservationIgnored private let spawns = SpawnWatch()
    @ObservationIgnored private let worker = DispatchQueue(label: "unstuck.sampler", qos: .utility)
    @ObservationIgnored private var quitting: Set<pid_t> = []
    @ObservationIgnored private var forceQuit: [pid_t: Issue] = [:]
    @ObservationIgnored private var notified: [String: Date] = [:]
    @ObservationIgnored private let historyURL: URL

    private init() {
        let env = ProcessInfo.processInfo.environment
        stuckMinutes = max(1, Int(env["UNSTUCK_STUCK_MINUTES"] ?? "") ?? 20)
        interval = max(2, TimeInterval(env["UNSTUCK_SAMPLE_SECONDS"] ?? "") ?? 15)
        let extra = (env["UNSTUCK_EXTRA_SIMPLE_APPS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        simpleApps = Catalog.simpleApps.union(extra.filter { !$0.isEmpty })
        sampler = Sampler(window: TimeInterval(stuckMinutes * 60), slack: interval + 5)
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Unstuck", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        historyURL = folder.appendingPathComponent("history.jsonl")
        handled = Self.loadHistory(from: historyURL)
    }

    var mood: Mood { !issues.isEmpty ? .needsYou : notes.isEmpty ? .calm : .busy }

    var menuSymbol: String {
        switch mood {
        case .calm: return "gauge.with.dots.needle.33percent"
        case .busy: return "gauge.with.dots.needle.67percent"
        case .needsYou: return "exclamationmark.triangle.fill"
        }
    }

    var statusTitle: String {
        switch mood {
        case .calm: return "All calm"
        case .busy: return "Busy, not stuck"
        case .needsYou: return issues.count == 1 ? "1 thing needs you" : "\(issues.count) things need you"
        }
    }

    var statusSubtitle: String {
        switch mood {
        case .calm: return "Watching for stuck apps"
        case .busy: return notes[0].title
        case .needsYou: return issues.count == 1 ? "Your call: quit it or leave it" : "Your call on each"
        }
    }

    func start() {
        Self.log("started · stuck after \(stuckMinutes) min · sampling every \(Int(interval)) s")
        spawns.start()
        Task {
            while !Task.isCancelled {
                await tick()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private func tick() async {
        let sampler = sampler
        let spawns = spawns
        let (stats, storms) = await withCheckedContinuation { continuation in
            worker.async { continuation.resume(returning: (sampler.sample(), spawns.storms())) }
        }
        evaluate(stats, storms)
    }

    private func evaluate(_ stats: [ProcStat], _ storms: [SpawnWatch.Storm]) {
        let me = getpid()
        let uid = getuid()
        let byPid = Dictionary(stats.map { ($0.row.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let totalCores = stats.reduce(0) { $0 + $1.recent }
        // Observation fires on every assignment, equal or not; only touch what changed so the
        // menu bar icon and an open panel don't re-render every tick.
        let cpu = min(100, Int((totalCores / Double(ProcessInfo.processInfo.activeProcessorCount) * 100).rounded()))
        if cpu != cpuPercent { cpuPercent = cpu }
        let free = Probe.memoryFreePercent()
        if free != memoryFree { memoryFree = free }
        let own = ((byPid[me]?.recent ?? 0) * 1_000).rounded() / 1_000
        if own != ownCPU { ownCPU = own }

        let apps = NSWorkspace.shared.runningApplications
        let appByPid = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let appByPath = Dictionary(apps.compactMap { app in app.bundleURL.map { ($0.path, app) } },
                                   uniquingKeysWith: { first, _ in first })
        func owner(of row: ProcRow) -> NSRunningApplication? {
            appByPid[row.pid] ?? Catalog.bundlePath(of: row.path).flatMap { appByPath[$0] }
        }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier

        var found: [Issue] = []
        var happening: [Note] = []

        for stat in stats where stat.row.uid == uid && stat.row.pid != me {
            guard let sustained = stat.sustained, sustained >= 0.8 else { continue }
            let row = stat.row
            if let app = appByPid[row.pid] {
                let name = app.localizedName ?? row.name
                if Catalog.isProtected(app.bundleIdentifier) {
                    happening.append(Note(id: "busy:\(row.pid)", symbol: "hammer", warning: false,
                                          title: "\(name) has been busy for \(stuckMinutes)+ min",
                                          detail: "A dev tool, so I'm leaving it alone."))
                } else if quitting.contains(row.pid) || forceQuit[row.pid] != nil {
                    continue
                } else if simpleApps.contains(app.bundleIdentifier ?? ""), row.pid != frontmost {
                    autoQuit(app, name: name, detail: stuckDetail(row))
                } else {
                    found.append(Issue(id: "stuck:\(app.bundleIdentifier ?? name)", kind: .stuckApp, pid: row.pid, name: name,
                                       title: "\(name) is hogging the CPU", detail: stuckDetail(row),
                                       actionLabel: "Quit", icon: app.icon))
                }
            } else if let app = owner(of: row) {
                guard !Catalog.isProtected(app.bundleIdentifier) else { continue }
                let name = app.localizedName ?? "an app"
                found.append(Issue(id: "helper:\(row.path)", kind: .stuckHelper, pid: row.pid, name: row.name,
                                   title: "Something in \(name) is hogging the CPU",
                                   detail: "\(row.name) has maxed out a core for \(stuckMinutes)+ min. Ending just that process leaves the rest of \(name) running.",
                                   actionLabel: "End process", icon: app.icon))
            } else if !row.path.hasPrefix("/System/"), !row.path.hasPrefix("/usr/") {
                happening.append(Note(id: "cli:\(row.pid)", symbol: "terminal", warning: false,
                                      title: "\(row.name) has been busy for \(stuckMinutes)+ min",
                                      detail: "\(Probe.commandLine(pid: row.pid) ?? row.path) · yours, so I'm leaving it alone."))
            }
        }

        // Launch loops hurt in two ways: the children's own CPU, and the system services every
        // launch wakes up (the osascript-per-second bug kept coreaudiod at 25% with ~8% direct cost).
        let strained = stats.filter { Catalog.launchSensitive.contains($0.row.name) && $0.recent >= 0.15 }
            .sorted { $0.recent > $1.recent }
        for storm in storms {
            guard let row = byPid[storm.parent]?.row else { continue }
            let app = owner(of: row)
            if let app, Catalog.isProtected(app.bundleIdentifier) {
                spawns.ignore(storm.parent)
                continue
            }
            guard storm.childCores >= 0.10 || (storm.childCores >= 0.03 && !strained.isEmpty) else { continue }
            let impact = strained.isEmpty ? "" : " Meanwhile "
                + strained.prefix(2).map { "\($0.row.name) is at \(Self.percent($0.recent))" }.joined(separator: " and ") + "."
            let cost = "About \(storm.perMinute) times a minute, costing \(Self.percent(storm.childCores)) of a core.\(impact)"
            if let app {
                let name = app.localizedName ?? row.name
                found.append(Issue(id: "storm:\(app.bundleIdentifier ?? name)", kind: .spawnStorm, pid: app.processIdentifier, name: name,
                                   title: "\(name) keeps launching \(storm.child)", detail: cost,
                                   actionLabel: "Quit \(name)", icon: app.icon))
            } else {
                happening.append(Note(id: "storm:\(row.pid)", symbol: "arrow.triangle.2.circlepath", warning: true,
                                      title: "\(row.name) keeps launching \(storm.child)",
                                      detail: "\(cost) \(Probe.commandLine(pid: row.pid) ?? row.path)"))
            }
        }
        let audio = stats.first { $0.row.name == "coreaudiod" }?.recent ?? 0
        if audio >= 0.15, !found.contains(where: { $0.kind == .spawnStorm }) {
            happening.append(Note(id: "audio", symbol: "speaker.wave.2", warning: true, title: "The audio system is busy",
                                  detail: "coreaudiod is at \(Self.percent(audio)). Usually an app polling audio settings in a loop."))
        }

        for (pid, issue) in forceQuit {
            if NSRunningApplication(processIdentifier: pid) == nil {
                forceQuit[pid] = nil
            } else {
                found.append(issue)
            }
        }

        happening += explanations(stats, totalCores: totalCores)

        let current = found.filter { !isSnoozed($0.id) }.sorted { ($0.kind.rawValue, $0.title) < ($1.kind.rawValue, $1.title) }
        if current != issues { issues = current }
        if happening != notes { notes = happening }
        for issue in issues where shouldNotify(issue.id) {
            Self.log("asking: \(issue.title) (pid \(issue.pid)) · \(issue.detail)")
            Notifier.ask(issue)
        }
        if memoryFree < 10, shouldNotify("memory", every: 7_200) {
            Notifier.tell(title: "Memory is running low", body: "Biggest users: \(biggestMemoryUsers(stats)).")
        }
    }

    private func explanations(_ stats: [ProcStat], totalCores: Double) -> [Note] {
        func cores(_ names: Set<String>) -> Double {
            stats.reduce(0) { names.contains($1.row.name) ? $0 + $1.recent : $0 }
        }
        var notes: [Note] = []
        if cores(Catalog.spotlight) >= 0.5 {
            notes.append(Note(id: "spotlight", symbol: "magnifyingglass", warning: false, title: "Spotlight is indexing",
                              detail: "Normal after a restart or lots of new files. It settles on its own."))
        }
        let dockerUp = stats.contains { $0.row.path.contains("/Docker.app/") }
        let docker = stats.reduce(0.0) { sum, stat in
            let isDocker = stat.row.path.contains("/Docker.app/") || stat.row.name.hasPrefix("com.docker")
                || (dockerUp && stat.row.name == "com.apple.Virtualization.VirtualMachine")
            return isDocker ? sum + stat.recent : sum
        }
        if docker >= 1 {
            notes.append(Note(id: "docker", symbol: "shippingbox", warning: false, title: "Docker is busy",
                              detail: "Building images or starting containers (\(String(format: "%.1f", docker)) cores). Temporary, and I'm not touching it."))
        }
        if cores(["backupd"]) >= 0.3 {
            notes.append(Note(id: "backup", symbol: "clock.arrow.circlepath", warning: false, title: "Time Machine is backing up",
                              detail: "It quiets down once the backup finishes."))
        }
        if cores(["photoanalysisd", "mediaanalysisd", "photolibraryd"]) >= 0.5 {
            notes.append(Note(id: "photos", symbol: "photo.on.rectangle", warning: false, title: "Photos is analyzing your library",
                              detail: "Background work that finishes on its own."))
        }
        if cores(["softwareupdated", "installd", "UpdateBrainService", "com.apple.MobileSoftwareUpdate.UpdateBrainService"]) >= 0.5 {
            notes.append(Note(id: "update", symbol: "arrow.down.circle", warning: false, title: "macOS is preparing an update",
                              detail: "It calms down once the download and prep finish."))
        }
        if stats.contains(where: { $0.row.name == "DisplayLinkUserAgent" }), cores(["WindowServer"]) >= 0.6, totalCores >= 5 {
            notes.append(Note(id: "displaylink", symbol: "display.2", warning: true, title: "External monitors may stutter",
                              detail: "They run through DisplayLink, which draws them in software, so they lag when the Mac is this busy."))
        }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            notes.append(Note(id: "heat", symbol: "thermometer.high", warning: true, title: "Your Mac is running hot",
                              detail: "macOS is slowing it down to cool off."))
        }
        if memoryFree < 15 {
            notes.append(Note(id: "memory", symbol: "memorychip", warning: true, title: "Memory is running low (\(memoryFree)% free)",
                              detail: "Biggest users: \(biggestMemoryUsers(stats))."))
        }
        return notes
    }

    // MARK: Actions

    func act(on issue: Issue) {
        Self.log("you chose \(issue.actionLabel): \(issue.title) (pid \(issue.pid))")
        issues.removeAll { $0.id == issue.id }
        switch issue.kind {
        case .stuckApp, .spawnStorm:
            guard let app = NSRunningApplication(processIdentifier: issue.pid) else { return }
            quitting.insert(issue.pid)
            app.terminate()
            confirmQuit(app, name: issue.name, detail: issue.detail, automatic: false)
        case .stuckHelper:
            kill(issue.pid, SIGTERM)
            record(Handled(date: Date(), title: "Ended \(issue.name)", detail: issue.title))
        case .quitFailed:
            NSRunningApplication(processIdentifier: issue.pid)?.forceTerminate()
            forceQuit[issue.pid] = nil
            record(Handled(date: Date(), title: "Force quit \(issue.name)", detail: "It wouldn't quit normally."))
        }
    }

    func leave(_ issue: Issue) {
        Self.log("you chose Leave it: \(issue.title)")
        let now = Date().timeIntervalSince1970
        var snoozes = (UserDefaults.standard.dictionary(forKey: "snoozes") as? [String: Double] ?? [:]).filter { $0.value > now }
        // A stuck app is an episode; a launch loop is how that app is built and won't change by tomorrow.
        snoozes[issue.id] = now + (issue.kind == .spawnStorm ? 30 : 1) * 86_400
        UserDefaults.standard.set(snoozes, forKey: "snoozes")
        forceQuit[issue.pid] = nil
        issues.removeAll { $0.id == issue.id }
    }

    func respond(issueID: String, action: String) {
        guard let issue = issues.first(where: { $0.id == issueID }) else { return }
        switch action {
        case "act": act(on: issue)
        case "leave": leave(issue)
        default: break
        }
    }

    private func autoQuit(_ app: NSRunningApplication, name: String, detail: String) {
        Self.log("quitting \(name) (pid \(app.processIdentifier)) on my own · \(detail)")
        quitting.insert(app.processIdentifier)
        app.terminate()
        confirmQuit(app, name: name, detail: detail, automatic: true)
    }

    /// A normal quit can stall on a save dialog or a frozen app; after a minute, offer Force Quit.
    private func confirmQuit(_ app: NSRunningApplication, name: String, detail: String, automatic: Bool) {
        let pid = app.processIdentifier
        Task {
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(2))
                guard app.isTerminated else { continue }
                Self.log("\(name) (pid \(pid)) quit")
                quitting.remove(pid)
                record(Handled(date: Date(), title: "Quit \(name)", detail: detail))
                if automatic {
                    Notifier.tell(title: "Quit \(name)", body: "\(detail). It quit normally, so nothing unsaved was lost.")
                }
                return
            }
            Self.log("\(name) (pid \(pid)) is still running a minute after Quit")
            quitting.remove(pid)
            let issue = Issue(id: "force:\(app.bundleIdentifier ?? name)", kind: .quitFailed, pid: pid, name: name,
                              title: "\(name) didn't quit",
                              detail: "It may be waiting on a save dialog or be frozen. Force quitting loses anything unsaved.",
                              actionLabel: "Force Quit", icon: app.icon)
            forceQuit[pid] = issue
            issues.insert(issue, at: 0)
            if shouldNotify(issue.id) { Notifier.ask(issue) }
        }
    }

    func replaceForSnapshot(issues: [Issue], notes: [Note], handled: [Handled], cpu: Int, memory: Int, own: Double) {
        self.issues = issues
        self.notes = notes
        self.handled = handled
        cpuPercent = cpu
        memoryFree = memory
        ownCPU = own
    }

    // MARK: Helpers

    private func stuckDetail(_ row: ProcRow) -> String {
        var parts = ["Maxed out a CPU core for \(stuckMinutes)+ min"]
        if let file = Probe.largestOpenFile(pid: row.pid), file.bytes >= 100_000_000 {
            parts.append("opening \(file.name) (\(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)))")
        }
        if row.cpuSeconds >= 3_600 {
            parts.append("\(Int(row.cpuSeconds / 3_600)) h of CPU time used")
        }
        return parts.joined(separator: " · ")
    }

    private func biggestMemoryUsers(_ stats: [ProcStat]) -> String {
        let uid = getuid()
        let dockerUp = stats.contains { $0.row.path.contains("/Docker.app/") }
        var totals: [String: Int] = [:]
        for stat in stats where stat.row.uid == uid {
            let name = dockerUp && stat.row.name == "com.apple.Virtualization.VirtualMachine"
                ? "Docker" : Catalog.appName(of: stat.row.path) ?? stat.row.name
            totals[name, default: 0] += stat.row.rssKB
        }
        return totals.sorted { $0.value > $1.value }.prefix(3)
            .map { "\($0.key) \(String(format: "%.1f GB", Double($0.value) / 1_048_576))" }
            .joined(separator: ", ")
    }

    private func isSnoozed(_ id: String) -> Bool {
        let until = (UserDefaults.standard.dictionary(forKey: "snoozes") as? [String: Double])?[id] ?? 0
        return until > Date().timeIntervalSince1970
    }

    private func shouldNotify(_ id: String, every seconds: TimeInterval = 86_400) -> Bool {
        if let last = notified[id], Date().timeIntervalSince(last) < seconds { return false }
        notified[id] = Date()
        return true
    }

    private func record(_ entry: Handled) {
        handled.insert(entry, at: 0)
        if handled.count > 20 { handled.removeLast(handled.count - 20) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        if let file = try? FileHandle(forWritingTo: historyURL) {
            file.seekToEndOfFile()
            file.write(line)
            try? file.close()
        } else {
            try? line.write(to: historyURL)
        }
    }

    private static func loadHistory(from url: URL) -> [Handled] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").suffix(20).reversed().compactMap { try? decoder.decode(Handled.self, from: Data($0.utf8)) }
    }

    /// stderr, which the login item sends to ~/Library/Logs/Unstuck.log.
    nonisolated static func log(_ message: String) {
        FileHandle.standardError.write(Data("\(stampFormat.string(from: Date())) \(message)\n".utf8))
    }

    nonisolated private static let stampFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format
    }()

    private static func percent(_ cores: Double) -> String {
        "\(Int((cores * 100).rounded()))%"
    }
}
