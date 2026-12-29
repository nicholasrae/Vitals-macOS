import Darwin
import Foundation

struct MemorySample {
    enum Pressure: String {
        case normal = "Normal", warning = "Warning", critical = "Critical"

        init?(level: Int32) {
            switch level {
            case 1: self = .normal
            case 2: self = .warning
            case 4: self = .critical
            default: return nil
            }
        }
    }

    var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    /// Swap, pressure and VM statistics can fail independently.
    var swapUsed: UInt64?
    var swapTotal: UInt64?
    var pressure: Pressure?
    /// False until macOS has reported page counts, so an empty sample isn't shown as 0%.
    var hasUsage = false

    var used: UInt64 { min(total, app + wired + compressed) }
    var free: UInt64 { total - min(total, used + cached) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var reading: String { hasUsage ? Format.percent(usedFraction) : "—" }
}

final class MemoryReader {
    func read() -> MemorySample {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        let gotPageSize = host_page_size(host, &pageSize) == KERN_SUCCESS

        var stats = vm_statistics64()
        let expected = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        var count = expected
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(expected)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        let gotSwap = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
            && swapSize == MemoryLayout<xsw_usage>.stride

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.stride
        let gotLevel = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0
            && levelSize == MemoryLayout<Int32>.stride

        return Self.sample(pageSize: gotPageSize ? UInt64(pageSize) : nil,
                           stats: result == KERN_SUCCESS && count == expected ? stats : nil,
                           swap: gotSwap ? swap : nil, pressureLevel: gotLevel ? level : nil)
    }

    static func sample(pageSize: UInt64?, stats: vm_statistics64?, swap: xsw_usage?,
                       pressureLevel: Int32?) -> MemorySample {
        var sample = MemorySample()
        sample.swapUsed = swap?.xsu_used
        sample.swapTotal = swap?.xsu_total
        sample.pressure = pressureLevel.flatMap(MemorySample.Pressure.init(level:))
        guard let page = pageSize, page > 0, let stats else { return sample }

        let purgeable = UInt64(stats.purgeable_count)
        let internalPages = UInt64(stats.internal_page_count)
        sample.app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        sample.wired = UInt64(stats.wire_count) * page
        sample.compressed = UInt64(stats.compressor_page_count) * page
        sample.cached = (UInt64(stats.external_page_count) + purgeable) * page
        sample.hasUsage = true
        return sample
    }
}
