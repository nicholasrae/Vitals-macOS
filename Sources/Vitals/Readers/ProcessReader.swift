import Foundation

struct ProcessEntry: Identifiable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var cpu: Double       // percent of one core
    var memory: UInt64    // resident bytes
}

struct ProcessSample {
    var topCPU: [ProcessEntry] = []
    var topMemory: [ProcessEntry] = []
    /// Nil time means the optional breakdown wasn't requested. A failed attempt
    /// has a time but no groups. An empty array means no known tools matched.
    var developerSampledAt: Date?
    var developerGroups: [DeveloperGroup]?

    func developerIsStale(at now: Date) -> Bool {
        guard let developerSampledAt else { return false }
        let age = now.timeIntervalSince(developerSampledAt)
        return age < 0 || age >= SamplingState.deadline
    }
}

/// Group by exact executable names only. Shared runtimes such as node, python
/// and shells can't reliably be assigned to an editor, agent or project.
struct DeveloperGroup: Identifiable {
    let name: String
    var id: String { name }
    private(set) var cpu = 0.0
    private(set) var memory: UInt64 = 0
    private(set) var executables: [String: Int] = [:]
    var count: Int { executables.values.reduce(0, +) }

    static func totalResidentSize(of groups: [DeveloperGroup]) -> UInt64? {
        var sum: UInt64 = 0
        for group in groups {
            let (bytes, overflow) = sum.addingReportingOverflow(group.memory)
            guard !overflow else { return nil }
            sum = bytes
        }
        return sum
    }

    private static func group(for executable: String) -> String? {
        switch executable {
        case "swift", "swiftc", "swift-driver", "swift-frontend", "swift-build", "swift-test": "Swift"
        case "clang", "clang++", "clangd": "Clang"
        case "Xcode", "xcodebuild", "XCBBuildService", "XCBuildService": "Xcode"
        case "Simulator", "simctl", "launchd_sim", "com.apple.CoreSimulator.CoreSimulatorService": "Simulator"
        case "Codex", "codex", "Codex Helper", "Codex Helper (Renderer)": "Codex"
        case "claude": "Claude CLI"
        case "T3 Code", "T3 Code Helper", "T3 Code Helper (Renderer)": "T3 Code"
        case "Docker Desktop", "com.docker.backend", "com.docker.virtualization", "docker", "docker-compose": "Docker"
        case "Ollama", "ollama": "Ollama"
        case "LM Studio", "LM Studio Helper (Renderer)": "LM Studio"
        case "llama-cli", "llama-server": "llama.cpp"
        case "ffmpeg", "ffprobe": "FFmpeg"
        case "Final Cut Pro": "Final Cut Pro"
        case "HandBrake", "HandBrakeCLI": "HandBrake"
        default: nil
        }
    }

    static func grouped(_ entries: [ProcessEntry]) -> [DeveloperGroup]? {
        guard !entries.isEmpty else { return nil }
        var matches: [String: DeveloperGroup] = [:]
        for entry in entries {
            guard let name = group(for: entry.name) else { continue }
            var group = matches[name] ?? DeveloperGroup(name: name)
            let (bytes, overflow) = group.memory.addingReportingOverflow(entry.memory)
            group.cpu += entry.cpu
            guard !overflow, group.cpu.isFinite else { return nil }
            group.memory = bytes
            group.executables[entry.name, default: 0] += 1
            matches[name] = group
        }
        return matches.values.sorted {
            if $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
            return $0.name < $1.name
        }
    }
}

/// Lists processes through `ps`, which needs no special entitlements.
final class ProcessReader {
    private let command = ReaderCommand()

    func read(limit: Int = 5, includeDeveloperGroups: Bool = false) -> ProcessSample {
        // Ask for a period as the decimal separator in every locale.
        guard let data = command.output("/bin/ps", arguments: ["-Aceo", "pid=,pcpu=,rss=,comm="],
                                        environment: ["LC_ALL": "C"], timeout: 3) else {
            return ProcessSample(developerSampledAt: includeDeveloperGroups ? Date() : nil)
        }
        return Self.parse(String(decoding: data, as: UTF8.self), limit: limit,
                          includeDeveloperGroups: includeDeveloperGroups)
    }

    /// Parses `ps -Aceo pid=,pcpu=,rss=,comm=` output into the top processes.
    static func parse(_ output: String, limit: Int = 5, includeDeveloperGroups: Bool = false) -> ProcessSample {
        guard limit > 0 else { return ProcessSample() }
        var entries: [ProcessEntry] = []
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4,
                  let pid = Int32(fields[0]),
                  let cpu = Double(fields[1]), cpu.isFinite, cpu >= 0,
                  let rssKB = UInt64(fields[2]), rssKB <= UInt64.max / 1024 else { continue }
            entries.append(ProcessEntry(pid: pid,
                                        name: fields[3].trimmingCharacters(in: .whitespaces),
                                        cpu: cpu,
                                        memory: rssKB * 1024))
        }

        return ProcessSample(
            topCPU: Array(entries.sorted { $0.cpu > $1.cpu }.prefix(limit)),
            topMemory: Array(entries.sorted { $0.memory > $1.memory }.prefix(limit)),
            developerSampledAt: includeDeveloperGroups ? Date() : nil,
            developerGroups: includeDeveloperGroups ? DeveloperGroup.grouped(entries) : nil
        )
    }
}
