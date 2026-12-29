import Foundation
import IOKit
import IOKit.ps

struct BatterySample {
    var level: Double = 0          // 0...1
    var isCharging = false
    var onACPower = false
    var minutesRemaining: Int?     // to empty, or to full while charging
    var cycleCount: Int?
    var health: Double?            // 0...1, current max capacity vs design
    var temperature: Double?       // °C
    var watts: Double?             // negative while discharging
}

final class BatteryReader {
    /// Missing fields are distinct from a valid empty battery.
    static func level(current: Double?, maximum: Double?) -> Double? {
        guard let current, let maximum, current.isFinite, maximum.isFinite,
              maximum > 0, (0...maximum).contains(current) else { return nil }
        return current / maximum
    }

    /// Returns nil on Macs without a readable internal battery.
    func read() -> BatterySample? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }

        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?
                    .takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }

            guard let level = Self.level(current: info[kIOPSCurrentCapacityKey] as? Double,
                                         maximum: info[kIOPSMaxCapacityKey] as? Double) else { continue }
            var sample = BatterySample(level: level)
            sample.isCharging = info[kIOPSIsChargingKey] as? Bool ?? false
            sample.onACPower = info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue

            let key = sample.isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            if let minutes = info[key] as? Int, minutes > 0 {
                sample.minutesRemaining = minutes
            }
            addRegistryDetails(to: &sample)
            return sample
        }
        return nil
    }

    private func addRegistryDetails(to sample: inout BatterySample) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        // Newer Macs keep some values only inside the "BatteryData" dictionary.
        let batteryData = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString,
                                                          kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        func number(_ key: String) -> NSNumber? {
            let top = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber
            return top ?? batteryData?[key] as? NSNumber
        }

        if let cycles = number("CycleCount")?.intValue, cycles >= 0 { sample.cycleCount = cycles }
        if let raw = number("AppleRawMaxCapacity")?.doubleValue, raw.isFinite, raw > 0,
           let design = number("DesignCapacity")?.doubleValue, design.isFinite, design > 0 {
            sample.health = min(1, raw / design)
        }
        // Hundredths of a degree. Zero means "not reported", so leave it empty and let
        // the popover fall back to the SMC's battery sensor.
        if let temperature = number("Temperature"), temperature.doubleValue > 100 {
            sample.temperature = temperature.doubleValue / 100
        }
        if let voltage = number("Voltage"), voltage.doubleValue > 0, let amperage = number("Amperage") {
            // Amperage is signed (negative while discharging) but may be stored unsigned;
            // int64Value reads both forms correctly.
            sample.watts = voltage.doubleValue / 1000 * Double(amperage.int64Value) / 1000
        }
    }
}
