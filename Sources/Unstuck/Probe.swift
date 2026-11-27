import Foundation

struct ProcRow {
    let pid: pid_t
    let ppid: pid_t
    let uid: uid_t
    let cpuSeconds: Double
    let rssKB: Int
    let path: String

    var name: String { path.hasPrefix("/") ? (path as NSString).lastPathComponent : path }
}

enum Probe {
    /// Every process with its cumulative CPU time. `ps` is setuid root, so this includes the
    /// system daemons (coreaudiod, WindowServer…) that libproc won't report to a normal app.
    static func processes() -> [ProcRow] {
        run("/bin/ps", ["-axo", "pid=,ppid=,uid=,time=,rss=,comm="])
            .split(separator: "\n")
            .compactMap(parse)
    }

    private static func parse(_ line: Substring) -> ProcRow? {
        let fields = line.split(separator: " ", maxSplits: 5)
        guard fields.count == 6, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]),
              let uid = uid_t(fields[2]), let rss = Int(fields[4]) else { return nil }
        return ProcRow(pid: pid, ppid: ppid, uid: uid, cpuSeconds: seconds(fields[3]), rssKB: rss,
                       path: fields[5].trimmingCharacters(in: .whitespaces))
    }

    /// `ps` prints CPU time as [dd-][hh:]mm:ss.ss, with minutes allowed past 59.
    private static func seconds(_ text: Substring) -> Double {
        var days = 0.0
        var clock = text
        if let dash = clock.firstIndex(of: "-") {
            days = Double(clock[..<dash]) ?? 0
            clock = clock[clock.index(after: dash)...]
        }
        let clockSeconds = clock.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        return days * 86_400 + clockSeconds
    }

    /// One sysctl and no child process, so it can run every second.
    static func kernelProcesses() -> ArraySlice<kinfo_proc> {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride)
    }

    static func name(of proc: kinfo_proc) -> String {
        withUnsafeBytes(of: proc.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The biggest of your own files a process has open, which usually says what it's chewing on.
    static func largestOpenFile(pid: pid_t) -> (name: String, bytes: Int64)? {
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 2048)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
        guard bytes > 0 else { return nil }
        var best: (name: String, bytes: Int64)?
        for fd in fds.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let length = info.pvip.vip_vi.vi_stat.vst_size
            guard path.hasPrefix("/Users/") || path.hasPrefix("/Volumes/"), !path.contains("/Library/"),
                  length > (best?.bytes ?? 0) else { continue }
            best = ((path as NSString).lastPathComponent, length)
        }
        return best
    }

    /// CPU seconds used by every child a process has launched and reaped, grandchildren included.
    static func childCPUSeconds(pid: pid_t) -> Double? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        return Double(info.ri_child_user_time + info.ri_child_system_time) * nanosecondsPerTick / 1e9
    }

    /// rusage times are Mach ticks, which aren't nanoseconds on Apple silicon.
    private static let nanosecondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom)
    }()

    /// The same number `memory_pressure` reports as "System-wide memory free percentage".
    static func memoryFreePercent() -> Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 ? Int(level) : 100
    }

    static func commandLine(pid: pid_t) -> String? {
        let text = run("/bin/ps", ["-o", "args=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count > 70 ? String(text.prefix(69)) + "…" : text
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
