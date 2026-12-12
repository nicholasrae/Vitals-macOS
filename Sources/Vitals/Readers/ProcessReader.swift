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
}

/// Lists processes through `ps`, which needs no special entitlements.
final class ProcessReader {
    func read(limit: Int = 5) -> ProcessSample {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        // `ps` prints decimals in the user's locale ("1,5" in many); ask for "1.5".
        process.environment = ["LC_ALL": "C"]

        do { try process.run() } catch { return ProcessSample() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return ProcessSample() }
        return Self.parse(String(decoding: data, as: UTF8.self), limit: limit)
    }

    /// Parses `ps -Aceo pid=,pcpu=,rss=,comm=` output into the top processes.
    static func parse(_ output: String, limit: Int = 5) -> ProcessSample {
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
            topMemory: Array(entries.sorted { $0.memory > $1.memory }.prefix(limit))
        )
    }
}
