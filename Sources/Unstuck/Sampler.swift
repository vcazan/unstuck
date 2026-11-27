import Foundation

struct ProcStat {
    let row: ProcRow
    /// Cores in use over roughly the last two minutes.
    let recent: Double
    /// Cores in use over the whole stuck window, once there's that much history.
    let sustained: Double?
}

/// Turns cumulative CPU time from successive `ps` runs into usage per process.
/// Not thread-safe: call it from one queue.
final class Sampler: @unchecked Sendable {
    private struct Track {
        var path: String
        var samples: [(time: Date, cpu: Double)]
    }

    private var tracks: [pid_t: Track] = [:]
    private let window: TimeInterval
    private let slack: TimeInterval
    private let uid = getuid()

    /// `slack` is how far the oldest sample may fall short of the window; at least one sample interval.
    init(window: TimeInterval, slack: TimeInterval = 15) {
        self.window = window
        self.slack = slack
    }

    func sample() -> [ProcStat] {
        let now = Date()
        var stats: [ProcStat] = []
        var next: [pid_t: Track] = [:]
        for row in Probe.processes() {
            var track = tracks[row.pid] ?? Track(path: row.path, samples: [])
            if track.path != row.path || row.cpuSeconds < (track.samples.last?.cpu ?? 0) {
                track = Track(path: row.path, samples: [])
            }
            track.samples.append((now, row.cpuSeconds))
            let keep = (row.uid == uid ? window : 0) + 120 + slack
            if let cut = track.samples.firstIndex(where: { now.timeIntervalSince($0.time) <= keep }), cut > 0 {
                track.samples.removeFirst(cut)
            }
            next[row.pid] = track
            stats.append(ProcStat(row: row,
                                  recent: Self.rate(track.samples, since: now.addingTimeInterval(-120)),
                                  sustained: sustained(track.samples, now: now)))
        }
        tracks = next
        return stats
    }

    private static func rate(_ samples: [(time: Date, cpu: Double)], since start: Date) -> Double {
        guard let last = samples.last, let first = samples.last(where: { $0.time <= start }) ?? samples.first,
              last.time > first.time else { return 0 }
        return max(0, (last.cpu - first.cpu) / last.time.timeIntervalSince(first.time))
    }

    private func sustained(_ samples: [(time: Date, cpu: Double)], now: Date) -> Double? {
        let start = now.addingTimeInterval(-window + slack)
        guard let first = samples.last(where: { $0.time <= start }), let last = samples.last,
              last.time.timeIntervalSince(first.time) >= window - slack else { return nil }
        return max(0, (last.cpu - first.cpu) / last.time.timeIntervalSince(first.time))
    }
}
