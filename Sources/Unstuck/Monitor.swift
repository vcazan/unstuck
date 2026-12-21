import AppKit
import Observation

@MainActor
@Observable
final class Monitor {
    static let shared = Monitor()

    enum Mood { case calm, busy, needsYou }

    struct Issue: Identifiable, Equatable {
        enum Kind: Int {
            case quitFailed, stuckApp, stuckHelper, spawnStorm, stuckContainer, idleHog

            var category: String {
                switch self {
                case .quitFailed: return "force"
                case .stuckHelper: return "end"
                case .stuckApp, .spawnStorm: return "quit"
                case .stuckContainer: return "restart"
                case .idleHog: return "stop"
                }
            }

            var symbol: String {
                switch self {
                case .spawnStorm: return "arrow.triangle.2.circlepath"
                case .stuckContainer: return "shippingbox"
                case .idleHog: return "memorychip"
                case .quitFailed, .stuckApp, .stuckHelper: return "flame"
                }
            }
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

    private struct DescribedServer {
        let started: Date
        /// "Next.js dev server for docs"
        let name: String
        /// "Serving port 3111, started Dec 9 from Cursor in ~/Projects/docs."
        let facts: String
    }

    private(set) var issues: [Issue] = []
    private(set) var notes: [Note] = []
    private(set) var handled: [Handled] = []
    private(set) var cpuPercent = 0
    private(set) var memoryFree = 100
    private(set) var memoryTight = false
    private(set) var swapGB = 0
    private(set) var ownCPU = 0.0
    var notificationsAllowed = true

    let stuckMinutes: Int
    let idleMinutes: Int
    let interval: TimeInterval
    @ObservationIgnored private let idleBytes: UInt64
    @ObservationIgnored private let simpleApps: Set<String>
    @ObservationIgnored private let sampler: Sampler
    @ObservationIgnored private let spawns = SpawnWatch()
    @ObservationIgnored private let worker = DispatchQueue(label: "unstuck.sampler", qos: .utility)
    /// For the Docker CLI, which can hang when Docker does, so it never holds up sampling.
    @ObservationIgnored private let helper = DispatchQueue(label: "unstuck.helper", qos: .utility)
    @ObservationIgnored private var quitting: Set<pid_t> = []
    @ObservationIgnored private var forceQuit: [pid_t: Issue] = [:]
    @ObservationIgnored private var notified: [String: Date] = [:]
    @ObservationIgnored private let historyURL: URL
    @ObservationIgnored private var rows: [pid_t: ProcRow] = [:]
    @ObservationIgnored private var quietSince: [pid_t: Date] = [:]
    @ObservationIgnored private var serviceRestarts: [String: [Date]] = [:]
    @ObservationIgnored private var containers: [String: [(time: Date, usage: Docker.Usage)]] = [:]
    @ObservationIgnored private var lastContainerCheck = Date.distantPast
    @ObservationIgnored private var checkingContainers = false
    @ObservationIgnored private var idleServers: [pid_t: DescribedServer?] = [:]
    @ObservationIgnored private var tabsDeadSince: [String: Date] = [:]
    @ObservationIgnored private var lastTabCheck = Date.distantPast
    @ObservationIgnored private var checkingTabs = false

    private init() {
        let env = ProcessInfo.processInfo.environment
        stuckMinutes = max(1, Int(env["UNSTUCK_STUCK_MINUTES"] ?? "") ?? 20)
        idleMinutes = max(1, Int(env["UNSTUCK_IDLE_MINUTES"] ?? "") ?? 60)
        idleBytes = UInt64(max(0.1, Double(env["UNSTUCK_IDLE_GB"] ?? "") ?? 4) * Double(MemoryPressure.gigabyte))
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
        let uid = getuid()
        let (stats, storms, memory, pressure) = await withCheckedContinuation { continuation in
            worker.async {
                let stats = sampler.sample()
                var memory: [pid_t: MemoryUse] = [:]
                for stat in stats where stat.row.uid == uid {
                    memory[stat.row.pid] = Probe.memory(pid: stat.row.pid)
                }
                continuation.resume(returning: (stats, spawns.storms(), memory, Probe.pressure()))
            }
        }
        evaluate(stats, storms, memory, pressure)
    }

    private func evaluate(_ stats: [ProcStat], _ storms: [SpawnWatch.Storm], _ memory: [pid_t: MemoryUse], _ pressure: MemoryPressure) {
        let me = getpid()
        let uid = getuid()
        let now = Date()
        let byPid = Dictionary(stats.map { ($0.row.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let totalCores = stats.reduce(0) { $0 + $1.recent }
        // Observation fires on every assignment, equal or not; only touch what changed so the
        // menu bar icon and an open panel don't re-render every tick.
        let cpu = min(100, Int((totalCores / Double(ProcessInfo.processInfo.activeProcessorCount) * 100).rounded()))
        if cpu != cpuPercent { cpuPercent = cpu }
        if pressure.freePercent != memoryFree { memoryFree = pressure.freePercent }
        if pressure.isTight != memoryTight { memoryTight = pressure.isTight }
        let swap = Int((Double(pressure.swapUsed) / Double(MemoryPressure.gigabyte)).rounded())
        if swap != swapGB { swapGB = swap }
        let own = ((byPid[me]?.recent ?? 0) * 1_000).rounded() / 1_000
        if own != ownCPU { ownCPU = own }

        rows = byPid.mapValues(\.row)
        quietSince = quietSince.filter { byPid[$0.key] != nil }
        for stat in stats where stat.row.uid == uid {
            if stat.recent >= 0.03 {
                quietSince[stat.row.pid] = nil
            } else if quietSince[stat.row.pid] == nil {
                quietSince[stat.row.pid] = now
            }
        }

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
            if let service = Catalog.restartableServices[row.name] {
                if let note = restartService(row, called: service) { happening.append(note) }
            } else if let app = appByPid[row.pid] {
                let name = app.localizedName ?? row.name
                let isVM = app.bundleIdentifier == Catalog.virtualMachineID
                if isVM && name.contains("Docker") {
                    // The Docker note and the container check say which container it is.
                    continue
                } else if Catalog.isProtected(app.bundleIdentifier) {
                    happening.append(Note(id: "busy:\(row.pid)", symbol: isVM ? "server.rack" : "hammer", warning: false,
                                          title: "\(name) has been busy for \(stuckMinutes)+ min",
                                          detail: isVM ? "A virtual machine, so I'm leaving it alone." : "A dev tool, so I'm leaving it alone."))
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
            } else if !Catalog.isSystem(row.path) {
                happening.append(Note(id: "cli:\(row.pid)", symbol: "terminal", warning: false,
                                      title: "\(row.name) has been busy for \(stuckMinutes)+ min",
                                      detail: "\(Probe.commandLine(pid: row.pid) ?? row.path) · yours, so I'm leaving it alone."))
            }
        }
        found += idleHogs(stats, memory, now: now)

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

        let docker = dockerCores(stats)
        if docker >= 0.8 {
            checkContainers(now: now)
        } else if !containers.isEmpty {
            containers = [:]
        }
        found += stuckContainers(now: now)
        if let cursor = apps.first(where: { $0.bundleIdentifier == Catalog.cursorID }) {
            checkTabs(cursorPID: cursor.processIdentifier, now: now)
        }

        happening += explanations(stats, totalCores: totalCores, docker: docker, memory: memory, pressure: pressure)

        let current = found.filter { !isSnoozed($0.id) }.sorted { ($0.kind.rawValue, $0.title) < ($1.kind.rawValue, $1.title) }
        if current != issues { issues = current }
        if happening != notes { notes = happening }
        for issue in issues where shouldNotify(issue.id) {
            Self.log("asking: \(issue.title) (pid \(issue.pid)) · \(issue.detail)")
            Notifier.ask(issue)
        }
        if pressure.isTight, shouldNotify("memory", every: 14_400) {
            Notifier.tell(title: "Memory is tight", body: memoryDetail(stats, memory, pressure))
        }
    }

    private func dockerCores(_ stats: [ProcStat]) -> Double {
        let dockerUp = stats.contains { $0.row.path.contains("/Docker.app/") }
        return stats.reduce(0.0) { sum, stat in
            let isDocker = stat.row.path.contains("/Docker.app/") || stat.row.name.hasPrefix("com.docker")
                || (dockerUp && stat.row.name == "com.apple.Virtualization.VirtualMachine")
            return isDocker ? sum + stat.recent : sum
        }
    }

    private func explanations(_ stats: [ProcStat], totalCores: Double, docker: Double,
                              memory: [pid_t: MemoryUse], pressure: MemoryPressure) -> [Note] {
        func cores(_ names: Set<String>) -> Double {
            stats.reduce(0) { names.contains($1.row.name) ? $0 + $1.recent : $0 }
        }
        var notes: [Note] = []
        if cores(Catalog.spotlight) >= 0.5 {
            notes.append(Note(id: "spotlight", symbol: "magnifyingglass", warning: false, title: "Spotlight is indexing",
                              detail: "Normal after a restart or lots of new files. It settles on its own."))
        }
        if docker >= 1 {
            var detail = "Building images or starting containers (\(String(format: "%.1f", docker)) cores). Usually temporary."
            if let busiest = containers.values.compactMap({ $0.last?.usage }).max(by: { $0.cores < $1.cores }), busiest.cores >= 0.5 {
                detail = "Mostly \(busiest.name), at \(String(format: "%.1f", busiest.cores)) cores. If one container stays maxed out for \(stuckMinutes) min, I'll ask about restarting it."
            }
            notes.append(Note(id: "docker", symbol: "shippingbox", warning: false, title: "Docker is busy", detail: detail))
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
        if pressure.isTight {
            notes.append(Note(id: "memory", symbol: "memorychip", warning: true, title: "Memory is tight",
                              detail: memoryDetail(stats, memory, pressure)))
        }
        return notes
    }

    private func memoryDetail(_ stats: [ProcStat], _ memory: [pid_t: MemoryUse], _ pressure: MemoryPressure) -> String {
        [pressure.summary, "Biggest users: \(MemoryPressure.biggestUsers(stats, memory))."].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: Memory held by idle processes

    /// Dev servers holding gigabytes while doing nothing. Apps are left out: they get the CPU checks,
    /// and Cursor's tabs get `checkTabs`.
    private func idleHogs(_ stats: [ProcStat], _ memory: [pid_t: MemoryUse], now: Date) -> [Issue] {
        idleServers = idleServers.filter { rows[$0.key] != nil }
        return stats.compactMap { stat -> Issue? in
            let row = stat.row
            guard let use = memory[row.pid], use.footprint >= idleBytes, let quiet = quietSince[row.pid] else { return nil }
            let idle = now.timeIntervalSince(quiet)
            // Swapped-out memory hasn't been touched in ages, so that alone shortens the wait.
            guard idle >= Double(idleMinutes * 60) || (use.mostlySwappedOut && idle >= 600) else { return nil }
            // Looked up once per process: it means running ps, and none of it changes while the server runs.
            if idleServers[row.pid] == nil { idleServers[row.pid] = .some(describeServer(row, use: use)) }
            guard let server = idleServers[row.pid] ?? nil else { return nil }
            let hours = Int(idle / 3_600)
            let state = use.mostlySwappedOut ? "Idle, and mostly pushed out to swap."
                : hours >= 1 ? "Idle for over \(hours) h." : "Idle for \(max(1, Int(idle / 60))) min."
            return Issue(id: "idle:\(row.pid)-\(Int(server.started.timeIntervalSince1970))", kind: .idleHog, pid: row.pid,
                         name: server.name, title: "\(server.name) is sitting on \(Words.size(use.footprint))",
                         detail: "\(state) \(server.facts) Stopping it frees the memory, and you can start it again anytime.",
                         actionLabel: "Stop", icon: nil)
        }
    }

    private func describeServer(_ row: ProcRow, use: MemoryUse) -> DescribedServer? {
        guard let server = IdleServer.find(row, use: use, threshold: idleBytes, in: rows),
              let started = Probe.startDate(pid: row.pid) else { return nil }
        let folder = Probe.workingDirectory(pid: row.pid)
        let command = Probe.arguments(pid: row.pid) ?? ""
        let tools = [("vite", "Vite dev server"), ("webpack", "webpack dev server"), ("astro", "Astro dev server"), ("storybook", "Storybook")]
        let tool = tools.first { command.range(of: "\\b\($0.0)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        let kind = row.name.hasPrefix("next-server") ? "Next.js dev server"
            : tool?.1 ?? (row.shortName == "node" ? "Node server" : row.shortName)
        var facts = "\(server.ports.count == 1 ? "Serving port" : "Serving ports") \(Words.list(server.ports.map(String.init)))"
        facts += ", started \(started.formatted(.dateTime.month(.abbreviated).day()))"
        if let app = Probe.startedBy(server.chain.last ?? row.pid, in: rows) { facts += " from \(app)" }
        if let folder { facts += " in \((folder as NSString).abbreviatingWithTildeInPath)" }
        return DescribedServer(started: started, name: folder.map { "\(kind) for \(($0 as NSString).lastPathComponent)" } ?? kind,
                               facts: facts + ".")
    }

    private func stop(_ issue: Issue) {
        let chain = Probe.launchChain(of: issue.pid, in: rows)
        let starts = chain.map { Probe.startDate(pid: $0) }
        // The id carries the start time, so a pid that's since been reused is left alone.
        guard let start = starts.first ?? nil, issue.id.hasSuffix("-\(Int(start.timeIntervalSince1970))") else {
            Self.log("\(issue.name) (pid \(issue.pid)) had already stopped")
            return
        }
        let freed = Probe.memory(pid: issue.pid).map { Words.size($0.footprint) }
        // Launchers first, so a watcher like nodemon can't start the server straight back up.
        for pid in chain.reversed() { kill(pid, SIGTERM) }
        Self.log("stopped \(issue.name) · pids \(chain.map(String.init).joined(separator: " "))")
        record(Handled(date: Date(), title: "Stopped \(issue.name)", detail: freed.map { "Freed about \($0)." } ?? "It had been sitting idle."))
        // A dev server holds nothing unsaved, so one that ignores the polite signal gets the firm one.
        Task {
            try? await Task.sleep(for: .seconds(10))
            for (pid, start) in zip(chain, starts) where start != nil && Probe.startDate(pid: pid) == start {
                kill(pid, SIGKILL)
            }
        }
    }

    // MARK: Stuck macOS services

    private func restartService(_ row: ProcRow, called service: String) -> Note? {
        let now = Date()
        let recent = (serviceRestarts[row.name] ?? []).filter { now.timeIntervalSince($0) < 6 * 3_600 }
        guard recent.count < 2 else {
            return Note(id: "service:\(row.name)", symbol: "gearshape.2", warning: true,
                        title: "\(service.prefix(1).uppercased() + service.dropFirst()) keeps getting stuck",
                        detail: "\(row.name) maxed out a core again after two restarts in 6 hours, so I'm leaving it. Restarting your Mac usually settles it.")
        }
        serviceRestarts[row.name] = recent + [now]
        kill(row.pid, SIGTERM)
        Self.log("restarted \(row.name) (pid \(row.pid)) · maxed out a core for \(stuckMinutes)+ min")
        let title = "Restarted \(service)"
        record(Handled(date: now, title: title, detail: "\(row.name) was stuck using a full core. macOS started it again."))
        // Restarting the notifications service drops anything posted while it's down.
        Task {
            try? await Task.sleep(for: .seconds(5))
            Notifier.tell(title: title, body: "\(row.name) had been stuck using a full CPU core for \(stuckMinutes)+ minutes. macOS started it again, and nothing was lost.")
        }
        return nil
    }

    // MARK: Docker containers

    private func checkContainers(now: Date) {
        guard !checkingContainers, now.timeIntervalSince(lastContainerCheck) >= 60, Docker.cli != nil else { return }
        checkingContainers = true
        lastContainerCheck = now
        helper.async {
            let usage = Docker.usage()
            Task { @MainActor in Monitor.shared.containersSampled(usage, at: Date()) }
        }
    }

    private func containersSampled(_ usage: [Docker.Usage], at time: Date) {
        checkingContainers = false
        let names = Set(usage.map(\.name))
        containers = containers.filter { names.contains($0.key) }
        for item in usage {
            var samples = containers[item.name] ?? []
            // A gap means Docker calmed down in between, so the clock starts over.
            if let last = samples.last, time.timeIntervalSince(last.time) > 180 { samples = [] }
            samples.append((time, item))
            samples.removeAll { time.timeIntervalSince($0.time) > Double(stuckMinutes * 60) + 180 }
            containers[item.name] = samples
        }
    }

    private func stuckContainers(now: Date) -> [Issue] {
        let window = Double(stuckMinutes * 60)
        return containers.compactMap { name, samples -> Issue? in
            // Containers are checked once a minute, so allow for one check's worth of jitter.
            guard let first = samples.first, let latest = samples.last?.usage,
                  now.timeIntervalSince(first.time) >= window - min(90, window / 10),
                  samples.allSatisfy({ $0.usage.cores >= 0.8 }) else { return nil }
            let use = latest.cores >= 1.5 ? "\(Int(latest.cores.rounded())) cores"
                : latest.cores >= 0.95 ? "a full core" : "\(Int(latest.cores * 100))% of a core"
            var detail = "Using \(use) for \(stuckMinutes)+ min"
            if let project = latest.project { detail += " in \(project)" }
            detail += "."
            let errors = latest.errorsPerMinute >= 10 ? (latest.errorsPerMinute + 5) / 10 * 10 : latest.errorsPerMinute
            if errors > 0 { detail += " Its log shows about \(errors) error\(errors == 1 ? "" : "s") a minute." }
            detail += " Restarting just this container usually clears it, and its data stays."
            let docker = "/Applications/Docker.app"
            return Issue(id: "container:\(name)", kind: .stuckContainer, pid: 0, name: name,
                         title: "Docker container \(name) is maxing out the CPU", detail: detail, actionLabel: "Restart",
                         icon: FileManager.default.fileExists(atPath: docker) ? NSWorkspace.shared.icon(forFile: docker) : nil)
        }
    }

    private func restartContainer(_ name: String) {
        containers[name] = nil
        helper.async {
            let restarted = Docker.restart(name)
            Task { @MainActor in
                Self.log(restarted ? "restarted container \(name)" : "couldn't restart container \(name)")
                Monitor.shared.record(restarted
                    ? Handled(date: Date(), title: "Restarted \(name)", detail: "The Docker container was stuck maxing out the CPU.")
                    : Handled(date: Date(), title: "Couldn't restart \(name)", detail: "Docker didn't respond. Docker Desktop can restart it."))
            }
        }
    }

    // MARK: Cursor tabs on stopped dev servers

    private func checkTabs(cursorPID: pid_t, now: Date) {
        guard !checkingTabs, now.timeIntervalSince(lastTabCheck) >= 300 else { return }
        checkingTabs = true
        lastTabCheck = now
        Task.detached(priority: .utility) {
            var dead: [DevTabs.Tab] = []
            if let port = DevTabs.debuggingPort(cursorPID: cursorPID) {
                dead = await DevTabs.deadTabs(debuggingPort: port)
            }
            await Monitor.shared.tabsChecked(dead, at: Date())
        }
    }

    private func tabsChecked(_ dead: [DevTabs.Tab], at time: Date) {
        checkingTabs = false
        let ids = Set(dead.map(\.id))
        tabsDeadSince = tabsDeadSince.filter { ids.contains($0.key) }
        for tab in dead where tabsDeadSince[tab.id] == nil { tabsDeadSince[tab.id] = time }
        // A server being restarted is gone for seconds; only tabs dead across three checks get unloaded.
        let due = dead.filter { time.timeIntervalSince(tabsDeadSince[$0.id] ?? time) >= 540 }
        guard !due.isEmpty else { return }
        for tab in due { tabsDeadSince[tab.id] = nil }
        Task.detached(priority: .utility) {
            var unloaded: [DevTabs.Tab] = []
            for tab in due {
                if await DevTabs.blank(tab) { unloaded.append(tab) }
            }
            await Monitor.shared.tabsUnloaded(unloaded)
        }
    }

    private func tabsUnloaded(_ tabs: [DevTabs.Tab]) {
        guard !tabs.isEmpty else { return }
        let ports = Set(tabs.map(\.port)).sorted().map(String.init)
        let what = tabs.count == 1 ? "a Cursor tab" : "\(tabs.count) Cursor tabs"
        let servers = ports.count == 1 ? "The dev server on port \(ports[0])" : "Dev servers on ports \(Words.list(ports))"
        let open = tabs.count == 1 ? "The tab stays open." : "Tabs stay open."
        Self.log("unloaded \(what) whose dev servers stopped · ports \(Words.list(ports))")
        record(Handled(date: Date(), title: "Unloaded \(what)", detail: "\(servers) had stopped. \(open)"))
        if shouldNotify("tabs", every: 3_600) {
            Notifier.tell(title: "Unloaded \(what)",
                          body: "\(servers) had stopped, so I pointed \(tabs.count == 1 ? "it" : "them") at a blank page to free the memory. \(open)")
        }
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
        case .idleHog:
            stop(issue)
        case .stuckContainer:
            restartContainer(issue.name)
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

    func replaceForSnapshot(issues: [Issue], notes: [Note], handled: [Handled], cpu: Int, memory: Int, own: Double, swap: Int? = nil) {
        self.issues = issues
        self.notes = notes
        self.handled = handled
        cpuPercent = cpu
        memoryFree = memory
        ownCPU = own
        memoryTight = swap != nil
        swapGB = swap ?? 0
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
