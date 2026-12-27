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
    private let command = ReaderCommand()

    func read(limit: Int = 5) -> ProcessSample {
        // Ask for a period as the decimal separator in every locale.
        guard let data = command.output("/bin/ps", arguments: ["-Aceo", "pid=,pcpu=,rss=,comm="],
                                        environment: ["LC_ALL": "C"], timeout: 3) else {
            return ProcessSample()
        }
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
