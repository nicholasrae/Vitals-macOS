import Foundation
import IOKit
import Metal

struct GPUInfo: Identifiable {
    var id: Int
    var name: String
    var utilization: Double        // 0...1
    var renderer: Double?
    var tiler: Double?
    var memoryInUse: UInt64?
    var cores: Int?
    /// How much memory Metal recommends one app keep resident on this GPU.
    var memoryBudget: UInt64?
}

struct GPUSample {
    var gpus: [GPUInfo] = []

    var utilization: Double { gpus.map(\.utilization).max() ?? 0 }
}

/// Reads GPU load from the graphics accelerator's performance statistics in the I/O registry.
/// Details that never change (name, core count, Metal's memory budget) are looked up once.
final class GPUReader {
    private struct Details {
        var name: String
        var cores: Int?
        var memoryBudget: UInt64?
    }

    private var details: [UInt64: Details] = [:]
    /// Metal devices by registry ID, so each accelerator gets its own device's numbers.
    private lazy var metalDevices: [UInt64: MTLDevice] = Dictionary(
        MTLCopyAllDevices().map { ($0.registryID, $0) }, uniquingKeysWith: { first, _ in first })

    func read() -> GPUSample {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOAccelerator"),
                                           &iterator) == KERN_SUCCESS else { return GPUSample() }
        defer { IOObjectRelease(iterator) }

        var sample = GPUSample()
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            guard let stats = property(service, "PerformanceStatistics") as? [String: Any] else { continue }
            func percent(_ key: String) -> Double? {
                (stats[key] as? NSNumber).map { min(1, max(0, $0.doubleValue / 100)) }
            }
            guard let utilization = percent("Device Utilization %") ?? percent("GPU Activity(%)") else { continue }

            let info = details(for: service)
            sample.gpus.append(GPUInfo(
                id: sample.gpus.count,
                name: info.name,
                utilization: utilization,
                renderer: percent("Renderer Utilization %"),
                tiler: percent("Tiler Utilization %"),
                memoryInUse: (stats["In use system memory"] as? NSNumber)?.uint64Value,
                cores: info.cores,
                memoryBudget: info.memoryBudget
            ))
        }
        return sample
    }

    private func details(for service: io_registry_entry_t) -> Details {
        var registryID: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(service, &registryID)
        if let cached = details[registryID] { return cached }

        let device = metalDevices[registryID] ?? metalDevices[parentID(of: service)]
        let found = Details(
            name: device?.name ?? registryName(of: service),
            cores: (property(service, "gpu-core-count") as? NSNumber)?.intValue,
            memoryBudget: device.map { $0.recommendedMaxWorkingSetSize }.flatMap { $0 > 0 ? $0 : nil })
        details[registryID] = found
        return found
    }

    private func property(_ service: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func parentID(of service: io_registry_entry_t) -> UInt64 {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(parent) }
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(parent, &id)
        return id
    }

    private func registryName(of service: io_registry_entry_t) -> String {
        // "model" lives on the accelerator (Apple silicon) or its parent device (Intel).
        var candidates = [service]
        var parent: io_registry_entry_t = 0
        if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS {
            candidates.append(parent)
        }
        defer { if parent != 0 { IOObjectRelease(parent) } }

        for entry in candidates {
            switch property(entry, "model") {
            case let text as String:
                return text
            case let data as Data:
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
                if !text.isEmpty { return text }
            default:
                continue
            }
        }
        return "GPU"
    }
}
