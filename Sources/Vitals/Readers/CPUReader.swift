import Darwin
import Foundation

struct CPUSample {
    var user: Double = 0      // 0...1
    var system: Double = 0    // 0...1
    var perCore: [Double] = []
    var loadAverage: [Double] = []
    var uptime: TimeInterval = 0
    var hasUsage = false

    var loadAverageText: String {
        guard loadAverage.count == 3, loadAverage.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return "Unavailable" }
        return loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  ")
    }

    var total: Double { min(1, user + system) }
    var idle: Double { max(0, 1 - total) }
}

/// Reads per-core CPU ticks and turns the deltas between two reads into usage.
final class CPUReader {
    private struct Ticks {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    }

    private var previous: [Ticks] = []

    func resetBaseline() { previous.removeAll() }

    func read() -> CPUSample {
        var sample = CPUSample()
        sample.uptime = ProcessInfo.processInfo.systemUptime

        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 { sample.loadAverage = loads }

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { resetBaseline(); return sample }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        guard Int(infoCount) >= Int(cpuCount) * Int(CPU_STATE_MAX) else { resetBaseline(); return sample }
        var current: [Ticks] = []
        current.reserveCapacity(Int(cpuCount))
        for core in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * core
            current.append(Ticks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ))
        }
        defer { previous = current }

        guard previous.count == current.count else {
            sample.perCore = [Double](repeating: 0, count: current.count)
            return sample
        }

        var userSum = 0.0, systemSum = 0.0, allSum = 0.0
        for (now, old) in zip(current, previous) {
            let user = Double(now.user &- old.user) + Double(now.nice &- old.nice)
            let system = Double(now.system &- old.system)
            let idle = Double(now.idle &- old.idle)
            let all = user + system + idle
            sample.perCore.append(all > 0 ? (user + system) / all : 0)
            userSum += user
            systemSum += system
            allSum += all
        }
        if allSum > 0 {
            sample.hasUsage = true
            sample.user = userSum / allSum
            sample.system = systemSum / allSum
        }
        return sample
    }
}
