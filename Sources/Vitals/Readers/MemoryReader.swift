import Darwin
import Foundation

struct MemorySample {
    enum Pressure: String {
        case normal = "Normal", warning = "Warning", critical = "Critical"
    }

    var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    var pressure: Pressure = .normal
    /// False until macOS has reported page counts, so an empty sample isn't shown as 0%.
    var hasUsage = false

    var used: UInt64 { min(total, app + wired + compressed) }
    var free: UInt64 { total - min(total, used + cached) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var reading: String { hasUsage ? Format.percent(usedFraction) : "—" }
}

final class MemoryReader {
    func read() -> MemorySample {
        var sample = MemorySample()

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = UInt64(pageSize)
            let purgeable = UInt64(stats.purgeable_count)
            let internalPages = UInt64(stats.internal_page_count)
            sample.app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
            sample.wired = UInt64(stats.wire_count) * page
            sample.compressed = UInt64(stats.compressor_page_count) * page
            sample.cached = (UInt64(stats.external_page_count) + purgeable) * page
            sample.hasUsage = true
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            sample.swapUsed = swap.xsu_used
            sample.swapTotal = swap.xsu_total
        }

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.stride
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0 {
            switch level {
            case 2: sample.pressure = .warning
            case 4: sample.pressure = .critical
            default: sample.pressure = .normal
            }
        }
        return sample
    }
}
