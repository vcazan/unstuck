import Foundation

/// `Unstuck --report [seconds]`: a one-off look at what's busy right now, for the terminal.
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
        print("busiest processes:")
        for stat in stats.sorted(by: { $0.recent > $1.recent }).prefix(12) {
            let owner = Catalog.appName(of: stat.row.path).map { " (\($0))" } ?? ""
            print("  \(String(format: "%5.1f%%", stat.recent * 100))  \(stat.row.name)\(owner)")
        }
        let names = Dictionary(stats.map { ($0.row.pid, $0.row.name) }, uniquingKeysWith: { first, _ in first })
        let storms = spawns.storms()
        print(storms.isEmpty ? "nothing is launching programs in a loop" : "launching programs in a loop:")
        for storm in storms {
            print("  \(names[storm.parent] ?? "pid \(storm.parent)") (pid \(storm.parent)) launches \(storm.child) about \(storm.perMinute)×/min, children using \(String(format: "%.1f", storm.childCores * 100))% of a core")
        }
    }
}
