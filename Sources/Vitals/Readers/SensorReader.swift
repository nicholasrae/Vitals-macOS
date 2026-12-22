import Foundation
import SMCKit

struct SensorReading: Identifiable {
    var id: String { name }
    var name: String
    var value: Double
    /// Hottest single sensor in the group, for temperature groups with several sensors.
    var peak: Double?
}

struct FanReading: Identifiable {
    var id: Int
    var rpm: Double
    var minimum: Double
    var maximum: Double

    private var hasValidRange: Bool {
        SMC.fanRPMRange.contains(rpm) && SMC.fanLimits(minimum: minimum, maximum: maximum) != nil
    }

    var canControl: Bool {
        #if MONITORING_ONLY
        false
        #else
        hasValidRange
        #endif
    }

    var fraction: Double {
        hasValidRange ? min(1, max(0, (rpm - minimum) / (maximum - minimum))) : 0
    }
}

struct SensorSample {
    var temperatures: [SensorReading] = []   // °C
    var voltages: [SensorReading] = []       // V
    var power: [SensorReading] = []          // W
    var fans: [FanReading] = []

    var cpuTemperature: Double? { temperatures.first { $0.name == "CPU" }?.value }
    var gpuTemperature: Double? { temperatures.first { $0.name == "GPU" }?.value }
    /// The value shown in the menu bar: CPU if known, otherwise the warmest group.
    var headlineTemperature: Double? { cpuTemperature ?? temperatures.map(\.value).max() }
    var isEmpty: Bool { temperatures.isEmpty && voltages.isEmpty && power.isEmpty && fans.isEmpty }
}

/// Reads temperature, voltage, power and fan sensors from the SMC.
/// Sensor keys differ between Mac models, so they are discovered once and grouped by name.
final class SensorReader {
    struct Group {
        var name: String
        var keys: [SMC.Key]
    }

    private let smc: SMC
    private var temperatureGroups: [Group] = []
    private var voltageKeys: [(name: String, key: SMC.Key)] = []
    private var powerKeys: [(name: String, key: SMC.Key)] = []
    /// Preserve the hardware index even when an earlier fan lacks a speed key.
    struct FanKeys {
        let index: Int
        let actual: SMC.Key
        let limits: ClosedRange<Double>?
    }
    private var fanKeys: [FanKeys] = []

    init?() {
        guard let smc = SMC() else { return nil }
        self.smc = smc
        discover()
    }

    private func discover() {
        let all = smc.allKeys()
        temperatureGroups = Self.temperatureGroups(in: all, chip: Self.chipName)

        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func named(_ table: [(String, String)]) -> [(name: String, key: SMC.Key)] {
            table.compactMap { code, label in byName[code].map { (label, $0) } }
        }
        powerKeys = named([
            ("PSTR", "System total"), ("PDTR", "Power adapter"), ("PPBR", "Battery"),
            ("PCPT", "CPU package"), ("PCPG", "GPU"),
        ])
        voltageKeys = named([
            ("VD0R", "DC in"), ("VP0R", "Main rail"), ("VCAC", "CPU core"), ("VG0C", "GPU core"),
        ])

        fanKeys = Self.discoverFans(byName, read: smc.read)
    }

    private static var chipName: String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var name = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0) == 0 else { return "" }
        return String(cString: name)
    }

    /// M3 chips report performance cores and GPU clusters under the same "Tf" prefix,
    /// so these need exact names. Key names follow the sensor table in the Stats app.
    private static let m3CPU: Set<String> = [
        "Te05", "Te0L", "Te0P", "Te0S",
        "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
    ]
    private static let m3GPU: Set<String> = [
        "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A",
    ]

    static func temperatureGroups(in all: [SMC.Key], chip: String) -> [Group] {
        let temperatures = all.filter { $0.name.hasPrefix("T") }
        var groups: [Group] = []

        /// Uses the first rule that matches any key.
        func group(_ name: String, _ rules: ((String) -> Bool)...) {
            for matches in rules {
                let keys = temperatures.filter { matches($0.name) }
                guard keys.isEmpty else {
                    groups.append(Group(name: name, keys: keys))
                    return
                }
            }
        }
        func prefixed(_ prefixes: String...) -> (String) -> Bool {
            { key in prefixes.contains { key.hasPrefix($0) } }
        }

        // Apple silicon uses lowercase second letters; fall back to the Intel prefix.
        let isM3 = chip.hasPrefix("Apple M3")
        group("CPU", { isM3 && m3CPU.contains($0) }, prefixed("Tp", "Te"), prefixed("TC"))
        group("GPU", { isM3 && m3GPU.contains($0) }, prefixed("Tg"), prefixed("TG"))
        group("Memory", prefixed("Tm"), prefixed("TM"))
        // Drive sensors are numbered ("TH0x"). "TN" keys hold other hardware's readings and,
        // on some Macs, plain counts that would drag the average down.
        group("SSD", { $0.hasPrefix("TH") && $0.dropFirst(2).first?.isNumber == true })
        group("Battery", { $0.hasPrefix("TB") && $0.hasSuffix("T") })
        group("Wireless", prefixed("TW"))
        group("Palm rest", { $0.hasPrefix("Ts") && $0.hasSuffix("P") })
        return groups
    }

    static func discoverFans(_ keys: [String: SMC.Key], read: (SMC.Key) -> Double?) -> [FanKeys] {
        guard let count = SMC.fanCount(keys["FNum"].flatMap(read)) else { return [] }
        return (0..<count).compactMap { index in
            guard let actual = keys["F\(index)Ac"] else { return nil }
            let limits = SMC.fanLimits(minimum: keys["F\(index)Mn"].flatMap(read),
                                       maximum: keys["F\(index)Mx"].flatMap(read))
            return FanKeys(index: index, actual: actual, limits: limits)
        }
    }

    func read() -> SensorSample {
        var sample = SensorSample()

        for group in temperatureGroups {
            let values = group.keys.compactMap { smc.read($0) }.filter { $0 > 1 && $0 < 125 }
            guard let peak = values.max() else { continue }
            sample.temperatures.append(SensorReading(
                name: group.name,
                value: values.reduce(0, +) / Double(values.count),
                peak: values.count > 1 ? peak : nil))
        }

        for (name, key) in powerKeys {
            if let value = smc.read(key), value.isFinite, value > 0.01, value < 1000 {
                sample.power.append(SensorReading(name: name, value: value))
            }
        }
        for (name, key) in voltageKeys {
            if let value = smc.read(key), value.isFinite, value > 0.01, value < 100 {
                sample.voltages.append(SensorReading(name: name, value: value))
            }
        }
        for keys in fanKeys {
            guard let rpm = smc.read(keys.actual), SMC.fanRPMRange.contains(rpm) else { continue }
            sample.fans.append(FanReading(id: keys.index, rpm: rpm,
                                          minimum: keys.limits?.lowerBound ?? 0,
                                          maximum: keys.limits?.upperBound ?? 0))
        }
        return sample
    }
}
