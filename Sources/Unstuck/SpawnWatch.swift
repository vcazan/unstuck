import Foundation

/// Finds programs that keep launching short-lived processes (an app running `osascript` every
/// second, a script in a loop). A 1 s scan only catches some of those children, so it is just
/// the trigger: suspects then get a kernel fork watch that counts every launch exactly, plus the
/// CPU their children burn, so a cheap `sleep` loop can be told apart from an expensive one.
final class SpawnWatch: @unchecked Sendable {
    struct Storm {
        let parent: pid_t
        let perMinute: Int
        let childCores: Double
        let child: String
    }

    var suspicion = 3
    var minimumWatch: TimeInterval = 90
    var stormPerMinute = 30

    private struct Seen {
        let ppid: pid_t
        let uid: uid_t
        let name: String
        let launcher: pid_t
        let first: Date
        let preexisting: Bool
    }

    private struct Watch {
        let source: DispatchSourceProcess
        let started: Date
        var forks: [Date] = []
        var childCPU: [(time: Date, seconds: Double)] = []
    }

    private let queue = DispatchQueue(label: "unstuck.spawns", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var seen: [pid_t: Seen] = [:]
    private var sightings: [(time: Date, launcher: pid_t, child: String)] = []
    private var watches: [pid_t: Watch] = [:]
    private var ignored: Set<pid_t> = []
    private var firstScan = true
    private let me = getpid()
    private let uid = getuid()

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.scan() }
        timer.resume()
        self.timer = timer
    }

    /// Launchers past the launch-rate threshold. Whether that's worth bothering anyone about
    /// depends on the cost, which the caller weighs.
    func storms() -> [Storm] {
        queue.sync {
            let now = Date()
            return watches.compactMap { pid, watch in
                guard now.timeIntervalSince(watch.started) >= minimumWatch else { return nil }
                let rate = perMinute(watch, now: now)
                guard rate >= stormPerMinute else { return nil }
                return Storm(parent: pid, perMinute: rate, childCores: childCores(watch, now: now), child: commonChild(of: pid))
            }
        }
    }

    /// Stop watching a launcher for good (until it exits), e.g. because it belongs to a protected app.
    func ignore(_ pid: pid_t) {
        queue.async { [self] in
            ignored.insert(pid)
            watches[pid]?.source.cancel()
            watches[pid] = nil
        }
    }

    private func scan() {
        let now = Date()
        let procs = Probe.kernelProcesses()
        var alive = Set<pid_t>(minimumCapacity: procs.count)
        var fresh: [pid_t: (ppid: pid_t, uid: uid_t, name: String)] = [:]
        for proc in procs {
            let pid = proc.kp_proc.p_pid
            alive.insert(pid)
            if seen[pid] == nil {
                fresh[pid] = (proc.kp_eproc.e_ppid, proc.kp_eproc.e_ucred.cr_uid, Probe.name(of: proc))
            }
        }
        func parent(of pid: pid_t) -> (ppid: pid_t, name: String)? {
            if let known = seen[pid] { return (known.ppid, known.name) }
            return fresh[pid].map { ($0.ppid, $0.name) }
        }
        for (pid, process) in fresh {
            var launcher = process.ppid
            while let up = parent(of: launcher), Catalog.shells.contains(up.name), up.ppid > 1, parent(of: up.ppid) != nil {
                launcher = up.ppid
            }
            seen[pid] = Seen(ppid: process.ppid, uid: process.uid, name: process.name, launcher: launcher, first: now, preexisting: firstScan)
        }
        firstScan = false
        for (pid, process) in seen where !alive.contains(pid) {
            seen[pid] = nil
            ignored.remove(pid)
            if !process.preexisting, now.timeIntervalSince(process.first) <= 5, process.launcher > 1, process.launcher != me {
                sightings.append((now, process.launcher, process.name))
            }
        }
        sightings.removeAll { now.timeIntervalSince($0.time) > 300 }

        var recent: [pid_t: Int] = [:]
        for sighting in sightings where now.timeIntervalSince(sighting.time) <= 120 {
            recent[sighting.launcher, default: 0] += 1
        }
        for (pid, count) in recent where count >= suspicion && watches[pid] == nil && !ignored.contains(pid) && seen[pid]?.uid == uid {
            watch(pid)
        }
        for (pid, watch) in watches {
            var updated = watch
            updated.forks.removeAll { now.timeIntervalSince($0) > 300 }
            updated.childCPU.removeAll { now.timeIntervalSince($0.time) > 300 }
            if let seconds = Probe.childCPUSeconds(pid: pid) {
                updated.childCPU.append((now, seconds))
            }
            if now.timeIntervalSince(watch.started) > 600 && perMinute(updated, now: now) < stormPerMinute {
                watch.source.cancel()
                watches[pid] = nil
            } else {
                watches[pid] = updated
            }
        }
    }

    private func watch(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: [.fork, .exit], queue: queue)
        source.setEventHandler { [weak self, unowned source] in
            guard let self else { return }
            if source.data.contains(.exit) {
                source.cancel()
                self.watches[pid] = nil
            } else {
                self.watches[pid]?.forks.append(Date())
            }
        }
        watches[pid] = Watch(source: source, started: Date())
        source.resume()
    }

    private func perMinute(_ watch: Watch, now: Date) -> Int {
        let span = min(300, now.timeIntervalSince(watch.started))
        guard span > 0 else { return 0 }
        let count = watch.forks.filter { now.timeIntervalSince($0) <= span }.count
        return Int((Double(count) / span * 60).rounded())
    }

    private func childCores(_ watch: Watch, now: Date) -> Double {
        guard let first = watch.childCPU.first, let last = watch.childCPU.last, last.time > first.time else { return 0 }
        return max(0, (last.seconds - first.seconds) / last.time.timeIntervalSince(first.time))
    }

    private func commonChild(of launcher: pid_t) -> String {
        var counts: [String: Int] = [:]
        for sighting in sightings where sighting.launcher == launcher && !Catalog.shells.contains(sighting.child) {
            counts[sighting.child, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key ?? "other programs"
    }
}
