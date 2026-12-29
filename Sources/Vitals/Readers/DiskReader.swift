import Foundation
import IOKit

struct VolumeInfo: Identifiable {
    var id: String { path }
    var path: String
    var name: String
    var total: UInt64
    var available: UInt64

    var used: UInt64 { total > available ? total - available : 0 }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

struct DiskSample {
    var volumes: [VolumeInfo] = []
    var readRate: Double = 0   // bytes per second
    var writeRate: Double = 0
    var hasReport = false
    var hasRates = false

    var root: VolumeInfo? { volumes.first { $0.path == "/" } }
}

final class DiskReader {
    private var rates = TransferRates<UInt64>()

    func resetBaseline() { rates.resetBaseline() }

    func read() -> DiskSample {
        sample(counters: ioBytes(), at: ProcessInfo.processInfo.systemUptime)
    }

    func sample(counters: [UInt64: ByteCounters]?, at uptime: TimeInterval) -> DiskSample {
        guard let counters, !counters.isEmpty else {
            resetBaseline()
            return DiskSample()
        }
        let rate = rates.update(counters, at: uptime)
        return DiskSample(readRate: rate.input, writeRate: rate.output,
                          hasReport: true, hasRates: rates.hasRates)
    }

    /// Querying a mounted volume may block, so it runs separately from sampling.
    static func volumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            let important = Int(values.volumeAvailableCapacityForImportantUsage ?? -1)
            let available = important >= 0 ? important : values.volumeAvailableCapacity ?? important
            guard available >= 0 else { return nil }
            return VolumeInfo(path: url.path,
                              name: values.volumeName ?? url.lastPathComponent,
                              total: UInt64(total),
                              available: UInt64(min(total, available)))
        }
    }

    /// Reading a mounted disk image also reads the drive its file is on, so counting
    /// both would double the rate. The image's own device is left out.
    static func isDiskImage(deviceClass: String) -> Bool {
        // "IOHDIX…" is the older disk image driver.
        deviceClass.contains("DiskImage") || deviceClass.hasPrefix("IOHDIX")
    }

    private static func parentClass(of service: io_registry_entry_t) -> String? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        return IOObjectCopyClass(parent)?.takeRetainedValue() as String?
    }

    /// The registry ID stays with a block storage driver until it detaches.
    private func ioBytes() -> [UInt64: ByteCounters]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var counters: [UInt64: ByteCounters] = [:]
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            // A partial scan cannot establish a total rate for all local drives.
            guard let deviceClass = Self.parentClass(of: service) else { return nil }
            guard !Self.isDiskImage(deviceClass: deviceClass) else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { return nil }
            guard let stats = IORegistryEntryCreateCFProperty(
                service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let read = stats["Bytes (Read)"] as? UInt64,
                  let written = stats["Bytes (Write)"] as? UInt64 else { return nil }
            counters[id] = (read, written)
        }
        return IOIteratorIsValid(iterator) != 0 ? counters : nil
    }
}
