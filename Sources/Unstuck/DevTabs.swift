import Foundation

/// Cursor's built-in browser keeps a preview tab loaded long after its dev server stops, and a
/// dev-mode page can grow to several gigabytes. When Cursor was started with a debugging port
/// (`--remote-debugging-port`), tabs on a dead localhost server get pointed at a blank page:
/// the tab stays where it is and its memory is freed. Nothing here leaves your Mac.
enum DevTabs {
    struct Tab: Sendable {
        let id: String
        let port: Int
        let socket: URL
    }

    private struct Target: Decodable {
        let id: String
        let type: String
        let url: String
        let webSocketDebuggerUrl: String?
    }

    private struct Reply: Decodable {
        struct Failure: Decodable { let message: String }
        let id: Int?
        let error: Failure?
    }

    private static let loopback: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    static func debuggingPort(cursorPID pid: pid_t) -> Int? {
        guard let arguments = Probe.arguments(pid: pid),
              let flag = arguments.range(of: #"--remote-debugging-port=\d+"#, options: .regularExpression) else { return nil }
        return Int(arguments[flag].split(separator: "=").last ?? "")
    }

    static func cursorPID(in rows: [ProcRow]) -> pid_t? {
        rows.first { $0.path.hasSuffix("/Cursor.app/Contents/MacOS/Cursor") }?.pid
    }

    /// Tabs showing a localhost page whose server no longer answers.
    static func deadTabs(debuggingPort port: Int) async -> [Tab] {
        guard let list = URL(string: "http://127.0.0.1:\(port)/json/list"),
              let (data, _) = try? await session.data(from: list),
              let targets = try? JSONDecoder().decode([Target].self, from: data) else { return [] }
        return targets.compactMap { target in
            guard target.type == "webview" || target.type == "page",
                  let page = URLComponents(string: target.url), page.scheme == "http" || page.scheme == "https",
                  loopback.contains(page.host ?? ""), let tabPort = page.port, tabPort >= 1024,
                  let socket = target.webSocketDebuggerUrl.flatMap(URL.init(string:)),
                  socket.host == "127.0.0.1" || socket.host == "localhost",
                  !accepts(port: tabPort) else { return nil }
            return Tab(id: target.id, port: tabPort, socket: socket)
        }
    }

    /// A renderer deep in swap can take a while to answer, so this waits up to 30 s.
    static func blank(_ tab: Tab) async -> Bool {
        let socket = session.webSocketTask(with: tab.socket)
        socket.resume()
        let navigated = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask {
                do {
                    try await socket.send(.string(#"{"id":1,"method":"Page.navigate","params":{"url":"about:blank"}}"#))
                    while true {
                        guard case .string(let text) = try await socket.receive(),
                              let reply = try? JSONDecoder().decode(Reply.self, from: Data(text.utf8)), reply.id == 1 else { continue }
                        return reply.error == nil
                    }
                } catch {
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(30))
                return false
            }
            let first = await group.next() ?? false
            socket.cancel(with: .goingAway, reason: nil)
            group.cancelAll()
            return first
        }
        socket.cancel(with: .goingAway, reason: nil)
        return navigated
    }

    /// Asks the port itself rather than listing sockets, which also sees servers run by other users.
    static func accepts(port: Int) -> Bool {
        connects(port: port, ipv6: false) || connects(port: port, ipv6: true)
    }

    private static func connects(port: Int, ipv6: Bool) -> Bool {
        let fd = Darwin.socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let result: Int32
        if ipv6 {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = in_port_t(UInt16(port).bigEndian)
            _ = inet_pton(AF_INET6, "::1", &address.sin6_addr)
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(port).bigEndian)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        // Slow to answer is still there; only a refusal counts as gone.
        guard Darwin.poll(&poller, 1, 1_000) == 1 else { return true }
        var failure: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size)
        return failure == 0
    }

    /// `Unstuck --unload-dead-tabs [port]`: does it once, now, without the usual wait.
    static func unloadNow(debuggingPort given: Int?) {
        guard let port = given ?? cursorPID(in: Probe.processes()).flatMap(debuggingPort(cursorPID:)) else {
            print("Cursor isn't running with a debugging port (--remote-debugging-port), so there's nothing to check")
            return
        }
        let tabs = blocking { await deadTabs(debuggingPort: port) }
        print(tabs.isEmpty ? "no tabs on stopped dev servers (debugging port \(port))" : "tabs on stopped dev servers: \(tabs.count)")
        for tab in tabs {
            let blanked = blocking { await blank(tab) }
            print("  port \(tab.port): \(blanked ? "unloaded" : "didn't answer")")
        }
    }

    /// For the command-line modes, which run before there's an app or a run loop to await on.
    static func blocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value!
    }
}

/// Written once by the task, read after the semaphore says it's done.
private final class ResultBox<T>: @unchecked Sendable {
    var value: T?
}
