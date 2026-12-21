import AppKit

/// `Unstuck --report [seconds]`: a one-off look at what's busy right now, for the terminal.
/// It only looks; nothing gets quit, stopped, restarted or unloaded.
enum Report {
    static func run(seconds: Double) {
        let spawns = SpawnWatch()
        spawns.suspicion = 2
        spawns.minimumWatch = seconds / 2
        spawns.stormPerMinute = 10
        spawns.start()
        let sampler = Sampler(window: 1_200)
        _ = sampler.sample()
        print("watching for \(Int(seconds)) s…")
        Thread.sleep(forTimeInterval: seconds)

        let stats = sampler.sample()
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let total = stats.reduce(0) { $0 + $1.recent }
        print("CPU in use: \(Int((total / cores * 100).rounded()))% of \(Int(cores)) cores · memory free: \(Probe.memoryFreePercent())% · thermal state: \(ProcessInfo.processInfo.thermalState.rawValue)")
        let apps = AppIndex()
        print("busiest processes:")
        for stat in stats.sorted(by: { $0.recent > $1.recent }).prefix(12) {
            let owner = (apps.owner(of: stat.row)?.localizedName ?? Catalog.appName(of: stat.row.path)).map { " (\($0))" } ?? ""
            print("  \(String(format: "%5.1f%%", stat.recent * 100))  \(stat.row.name)\(owner)")
        }
        let rows = Dictionary(stats.map { ($0.row.pid, $0.row) }, uniquingKeysWith: { first, _ in first })
        let storms = spawns.storms()
        print(storms.isEmpty ? "nothing is launching programs in a loop" : "launching programs in a loop:")
        for storm in storms {
            print("  \(rows[storm.parent]?.name ?? "pid \(storm.parent)") (pid \(storm.parent)) launches \(storm.child) about \(storm.perMinute)×/min, children using \(String(format: "%.1f", storm.childCores * 100))% of a core\(owner(of: storm.parent, in: rows, apps: apps))")
        }

        let uid = getuid()
        var memory: [pid_t: MemoryUse] = [:]
        for stat in stats where stat.row.uid == uid {
            memory[stat.row.pid] = Probe.memory(pid: stat.row.pid)
        }
        let pressure = Probe.pressure()
        print("memory: \(pressure.freePercent)% free by macOS's count · \(Words.size(pressure.swapUsed)) of \(Words.size(pressure.swapTotal)) swap used · \(Words.size(pressure.compressed)) compressed · \(Words.size(pressure.diskFree)) of disk free · \(pressure.isTight ? "tight" : "fine")")
        print("biggest memory users: \(MemoryPressure.biggestUsers(stats, memory))")
        idle(stats, memory)
        containers(stats)
        tabs(stats)
        let services = stats.filter { $0.row.uid == uid && Catalog.restartableServices[$0.row.name] != nil }
        print("restartable services: " + services.map { "\($0.row.name) \(Int(($0.recent * 100).rounded()))%" }.joined(separator: ", "))
    }

    /// Whose launcher it is: a loop inside an app Unstuck protects never becomes a card.
    private static func owner(of pid: pid_t, in rows: [pid_t: ProcRow], apps: AppIndex) -> String {
        guard let row = rows[pid], let app = apps.owner(of: row) else { return "" }
        let name = app.localizedName ?? "an app"
        let whose = app.processIdentifier == pid ? name : "part of \(name)"
        return Catalog.isProtected(app.bundleIdentifier) ? " · \(whose), which Unstuck leaves alone" : " · \(whose)"
    }

    private static func idle(_ stats: [ProcStat], _ memory: [pid_t: MemoryUse]) {
        let gigabytes = Double(ProcessInfo.processInfo.environment["UNSTUCK_IDLE_GB"] ?? "") ?? 4
        let threshold = UInt64(max(0.1, gigabytes) * Double(MemoryPressure.gigabyte))
        let rows = Dictionary(stats.map { ($0.row.pid, $0.row) }, uniquingKeysWith: { first, _ in first })
        let idle = stats.compactMap { stat -> (ProcStat, MemoryUse, IdleServer)? in
            guard stat.recent < 0.03, let use = memory[stat.row.pid],
                  let server = IdleServer.find(stat.row, use: use, threshold: threshold, in: rows) else { return nil }
            return (stat, use, server)
        }
        print(idle.isEmpty ? "no idle dev server is holding \(Words.size(threshold)) or more"
            : "idle dev servers holding \(Words.size(threshold)) or more (asked about once idle for an hour):")
        for (stat, use, server) in idle {
            let folder = Probe.workingDirectory(pid: stat.row.pid).map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "?"
            let away = max(0, Int((1 - Double(use.resident) / Double(max(use.footprint, 1))) * 100))
            let from = Probe.startedBy(server.chain.last ?? stat.row.pid, in: rows) ?? "a shell"
            print("  \(stat.row.name) · \(Words.size(use.footprint)), \(away)% of it swapped or compressed · port \(server.ports.map(String.init).joined(separator: ", ")) · in \(folder) · from \(from)")
            print("    Stop would end: " + server.chain.map { "\($0) \(rows[$0]?.shortName ?? "?")" }.joined(separator: ", "))
        }
    }

    private static func containers(_ stats: [ProcStat]) {
        guard Docker.cli != nil, stats.contains(where: { $0.row.path.contains("/Docker.app/") }) else { return }
        let usage = Docker.usage().sorted { $0.cores > $1.cores }
        print(usage.isEmpty ? "Docker: no running containers" : "Docker containers by CPU:")
        for item in usage.prefix(5) {
            let project = item.project.map { " (\($0))" } ?? ""
            let errors = item.errorsPerMinute > 0 ? " · \(item.errorsPerMinute) log lines with errors in the last minute" : ""
            print("  \(String(format: "%5.2f", item.cores)) cores  \(item.name)\(project)\(errors)")
        }
    }

    private static func tabs(_ stats: [ProcStat]) {
        guard let cursor = DevTabs.cursorPID(in: stats.map(\.row)) else { return }
        guard let port = DevTabs.debuggingPort(cursorPID: cursor) else {
            print("Cursor tabs: not checked, Cursor wasn't started with --remote-debugging-port")
            return
        }
        let tabs = DevTabs.blocking { await DevTabs.deadTabs(debuggingPort: port) }
        let ports = Set(tabs.map(\.port)).sorted().map(String.init)
        print(tabs.isEmpty ? "Cursor tabs on stopped dev servers: none" : "Cursor tabs on stopped dev servers: \(tabs.count) (ports \(Words.list(ports)))")
    }
}
