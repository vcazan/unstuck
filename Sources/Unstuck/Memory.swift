import Foundation

/// What a process really costs. Resident memory alone misses what macOS has compressed or pushed
/// out to swap, which is exactly where a dev server left running for days keeps its gigabytes.
struct MemoryUse {
    let footprint: UInt64
    /// The part of the footprint sitting in RAM right now.
    let resident: UInt64

    /// Mostly compressed or in swap, which means nothing has touched it in a long while.
    var mostlySwappedOut: Bool { resident < footprint / 4 }
}

struct MemoryPressure {
    static let gigabyte: UInt64 = 1 << 30

    /// macOS's own figure, the one `memory_pressure` prints. It stays comfortable while swap fills up
    /// and eats the disk, which is why swap and free disk count here too.
    let freePercent: Int
    let swapUsed: UInt64
    let swapTotal: UInt64
    let compressed: UInt64
    let diskFree: UInt64
    let physical: UInt64

    var isTight: Bool {
        freePercent < 15
            || swapUsed >= max(8 * Self.gigabyte, physical / 100 * 15)
            || (diskFree < 15 * Self.gigabyte && swapUsed >= 4 * Self.gigabyte)
    }

    /// "60 GB is in swap and only 12 GB of disk is left."
    var summary: String? {
        var parts: [String] = []
        if swapUsed >= Self.gigabyte { parts.append("\(Words.size(swapUsed)) is in swap") }
        if diskFree < 20 * Self.gigabyte { parts.append("only \(Words.size(diskFree)) of disk is left") }
        if freePercent < 15 { parts.append("just \(freePercent)% is free") }
        guard !parts.isEmpty else { return nil }
        let sentence = Words.list(parts)
        return sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
    }

    /// The three biggest, counting each app as a whole and Docker's virtual machine as Docker.
    static func biggestUsers(_ stats: [ProcStat], _ memory: [pid_t: MemoryUse]) -> String {
        let dockerUp = stats.contains { $0.row.path.contains("/Docker.app/") }
        let rows = Dictionary(stats.map { ($0.row.pid, $0.row) }, uniquingKeysWith: { first, _ in first })
        func owner(_ row: ProcRow) -> String {
            if dockerUp && row.name == "com.apple.Virtualization.VirtualMachine" { return "Docker" }
            return Probe.appName(of: row, in: rows) ?? row.shortName
        }
        var totals: [String: UInt64] = [:]
        for stat in stats {
            guard let use = memory[stat.row.pid] else { continue }
            totals[owner(stat.row), default: 0] += use.footprint
        }
        return totals.sorted { $0.value > $1.value }.prefix(3)
            .map { "\($0.key) \(Words.size($0.value))" }
            .joined(separator: ", ")
    }
}

/// A dev server worth asking about: Node and friends, listening on a port, not part of an app, and
/// started by a person or an agent. Language servers and MCP servers talk over pipes rather than
/// ports, so they never qualify; neither does anything launchd or a keep-alive script would just
/// start again.
struct IdleServer {
    let chain: [pid_t]
    let ports: [Int]

    static func find(_ row: ProcRow, use: MemoryUse, threshold: UInt64, in rows: [pid_t: ProcRow]) -> IdleServer? {
        guard row.uid == getuid(), row.pid != getpid(), use.footprint >= threshold, Catalog.isDevLauncher(row.name),
              !Catalog.isSystem(row.path), Probe.appName(of: row, in: rows) == nil else { return nil }
        let ports = Probe.listeningPorts(pid: row.pid)
        guard !ports.isEmpty else { return nil }
        let chain = Probe.launchChain(of: row.pid, in: rows)
        guard let top = chain.last, let parent = rows[top].flatMap({ rows[$0.ppid] }), parent.pid > 1,
              !Probe.runsScript(parent) else { return nil }
        return IdleServer(chain: chain, ports: ports)
    }
}

enum Words {
    static func size(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / Double(MemoryPressure.gigabyte)
        return gigabytes >= 10 ? "\(Int(gigabytes.rounded())) GB" : String(format: "%.1f GB", gigabytes)
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}
