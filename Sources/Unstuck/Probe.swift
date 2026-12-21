import Foundation

struct ProcRow {
    let pid: pid_t
    let ppid: pid_t
    let uid: uid_t
    let cpuSeconds: Double
    let rssKB: Int
    let path: String

    var name: String { path.hasPrefix("/") ? (path as NSString).lastPathComponent : path }
    /// Without the version some tools add to their process title: `next-server (v16.3.0)` is `next-server`.
    var shortName: String { name.components(separatedBy: " (").first ?? name }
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

    /// Works for your own processes, which is all Unstuck ever acts on.
    static func memory(pid: pid_t) -> MemoryUse? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        return MemoryUse(footprint: info.ri_phys_footprint, resident: info.ri_resident_size)
    }

    static func pressure() -> MemoryPressure {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) != 0 { swap = xsw_usage() }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        var volume = statfs()
        let diskFree = statfs("/System/Volumes/Data", &volume) == 0 ? UInt64(volume.f_bavail) * UInt64(volume.f_bsize) : 0
        return MemoryPressure(freePercent: memoryFreePercent(), swapUsed: swap.xsu_used, swapTotal: swap.xsu_total,
                              compressed: status == KERN_SUCCESS ? UInt64(stats.compressor_page_count) * UInt64(pageSize) : 0,
                              diskFree: diskFree, physical: ProcessInfo.processInfo.physicalMemory)
    }

    private static let host = mach_host_self()

    /// Where the executable really is. `ps` shows the title a process gave itself instead, and
    /// Cursor's extension hosts and dev servers retitle themselves.
    static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    static func workingDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// TCP ports the process is listening on.
    static func listeningPorts(pid: pid_t) -> [Int] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard used > 0 else { return [] }
        var ports = Set<Int>()
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  Int(info.psi.soi_kind) == Int(SOCKINFO_TCP),
                  Int(info.psi.soi_proto.pri_tcp.tcpsi_state) == Int(TSI_S_LISTEN) else { continue }
            ports.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return ports.sorted()
    }

    /// A shell running a script file, like a keep-alive loop, rather than commands someone typed
    /// or an agent sent (`zsh -c …`).
    static func runsScript(_ row: ProcRow) -> Bool {
        guard Catalog.shells.contains(row.name), let arguments = arguments(pid: row.pid) else { return false }
        let rest = arguments.split(separator: " ").dropFirst()
        return !rest.contains("-c") && rest.contains { !$0.hasPrefix("-") }
    }

    /// With the pid, this tells one process from a later one that reused its pid.
    static func startDate(pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    /// The process plus the npm/node launchers above it, so stopping a dev server doesn't leave
    /// `npm run dev` behind to start it again. The walk ends at a shell, an app or launchd.
    static func launchChain(of pid: pid_t, in rows: [pid_t: ProcRow]) -> [pid_t] {
        var chain = [pid]
        var current = rows[pid]
        while let parent = current.flatMap({ rows[$0.ppid] }), parent.pid > 1, parent.pid != getpid(), parent.uid == getuid(),
              Catalog.bundlePath(of: parent.path) == nil, !Catalog.isSystem(parent.path), Catalog.isDevLauncher(parent.name),
              // A launcher running other servers too stays, so stopping one never takes its siblings down.
              !rows.values.contains(where: { $0.ppid == parent.pid && $0.pid != current?.pid }) {
            chain.append(parent.pid)
            current = parent
        }
        return chain
    }

    /// The app a process was started from, looking through shells: "Cursor" for a server an agent started.
    static func startedBy(_ pid: pid_t, in rows: [pid_t: ProcRow]) -> String? {
        var current = rows[pid]?.ppid ?? 0
        while current > 1, let row = rows[current] {
            if let app = appName(of: row, in: rows) { return app }
            guard Catalog.shells.contains(row.name) else { return nil }
            current = row.ppid
        }
        return nil
    }

    /// The app a process belongs to. Helpers that retitle themselves ("Cursor Helper (Plugin):
    /// extension-host …") lose their path, but their parent app still says whose they are.
    static func appName(of row: ProcRow, in rows: [pid_t: ProcRow]) -> String? {
        if let app = Catalog.appName(of: row.path) { return app }
        guard let parent = rows[row.ppid], let app = Catalog.appName(of: parent.path), row.name.hasPrefix(app) else { return nil }
        return app
    }

    static func commandLine(pid: pid_t) -> String? {
        guard let text = arguments(pid: pid) else { return nil }
        return text.count > 70 ? String(text.prefix(69)) + "…" : text
    }

    static func arguments(pid: pid_t) -> String? {
        let text = run("/bin/ps", ["-ww", "-o", "args=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 30) -> String {
        execute(tool, arguments, timeout: timeout).output
    }

    /// Ends the tool if it runs past `timeout`, so a hung CLI (Docker's, when Docker is wedged) can't stall Unstuck.
    static func execute(_ tool: String, _ arguments: [String], timeout: TimeInterval = 30,
                        includeErrors: Bool = false) -> (output: String, status: Int32) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = includeErrors ? pipe : FileHandle.nullDevice
        guard (try? task.run()) != nil else { return ("", -1) }
        let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        watchdog.cancel()
        return (String(decoding: data, as: UTF8.self), task.terminationStatus)
    }
}
