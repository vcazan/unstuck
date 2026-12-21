import Foundation

/// Docker runs every container inside one virtual machine, so from the outside a stuck container
/// looks like Docker being busy. Its CLI says which container it is. Only asked while that VM is
/// working hard, so an idle Docker costs nothing.
enum Docker {
    struct Usage {
        let name: String
        let cores: Double
        let project: String?
        /// Log lines mentioning an error in the last minute, looked up only for busy containers.
        let errorsPerMinute: Int
    }

    static let cli: String? = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                               "/Applications/Docker.app/Contents/Resources/bin/docker"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static func usage() -> [Usage] {
        guard let cli else { return [] }
        var projects: [String: String] = [:]
        for line in Probe.run(cli, ["ps", "--format", "{{.Names}}\t{{.Label \"com.docker.compose.project\"}}"], timeout: 20)
            .split(separator: "\n") {
            let parts = line.split(separator: "\t")
            if parts.count == 2 { projects[String(parts[0])] = String(parts[1]) }
        }
        return Probe.run(cli, ["stats", "--no-stream", "--format", "{{.Name}}\t{{.CPUPerc}}"], timeout: 30)
            .split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\t")
                guard parts.count == 2, let percent = Double(parts[1].replacingOccurrences(of: "%", with: "")) else { return nil }
                let name = String(parts[0])
                let cores = percent / 100
                return Usage(name: name, cores: cores, project: projects[name],
                             errorsPerMinute: cores >= 0.8 ? errorsPerMinute(cli, name) : 0)
            }
    }

    /// Counted, never shown: container logs can hold anything.
    private static func errorsPerMinute(_ cli: String, _ name: String) -> Int {
        Probe.execute(cli, ["logs", "--since", "60s", name], timeout: 15, includeErrors: true).output
            .split(separator: "\n")
            .filter { $0.range(of: "error", options: .caseInsensitive) != nil }
            .count
    }

    static func restart(_ name: String) -> Bool {
        guard let cli else { return false }
        return Probe.execute(cli, ["restart", name], timeout: 90).status == 0
    }
}
