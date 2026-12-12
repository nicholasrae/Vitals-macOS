import Foundation

struct BluetoothDevice: Identifiable {
    struct Battery: Identifiable {
        var id: String { label }
        var label: String      // "Battery", "Left", "Right", "Case"
        var level: Double      // 0...1
    }

    var id: String
    var name: String
    var kind: String?          // "Headphones", "Keyboard", …
    var batteries: [Battery] = []

    var symbol: String {
        switch kind?.lowercased() {
        case "headphones", "headset": "headphones"
        case "keyboard": "keyboard"
        case "mouse": "computermouse"
        case "trackpad": "rectangle.and.hand.point.up.left"
        case "speaker", "loudspeaker": "hifispeaker"
        case "gamepad", "game controller", "joystick": "gamecontroller"
        default: "dot.radiowaves.left.and.right"
        }
    }

    var lowestBattery: Double? { batteries.map(\.level).min() }
}

struct BluetoothSample {
    var isOn = false
    var connected: [BluetoothDevice] = []
    var paired: [String] = []      // known but not connected

    var lowestBattery: Double? { connected.compactMap(\.lowestBattery).min() }
}

/// Reads Bluetooth devices from the system's own report. This needs no Bluetooth
/// permission and includes battery levels for AirPods, keyboards, mice and trackpads.
final class BluetoothReader {
    private static let batteryKeys: [(key: String, label: String)] = [
        ("device_batteryLevelMain", "Battery"),
        ("device_batteryLevelLeft", "Left"),
        ("device_batteryLevelRight", "Right"),
        ("device_batteryLevelCase", "Case"),
    ]

    /// Returns nil when the report can't be read (for example, no Bluetooth hardware).
    func read() -> BluetoothSample? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "10", "SPBluetoothDataType"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return Self.parse(data)
    }

    /// Parses the report's JSON; nil when it isn't a Bluetooth report.
    static func parse(_ data: Data) -> BluetoothSample? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let report = (root["SPBluetoothDataType"] as? [[String: Any]])?.first else { return nil }

        var sample = BluetoothSample()
        let controller = report["controller_properties"] as? [String: Any]
        sample.isOn = controller?["controller_state"] as? String == "attrib_on"

        for (name, info) in devices(report["device_connected"]) {
            var device = BluetoothDevice(id: info["device_address"] as? String ?? name,
                                         name: name,
                                         kind: info["device_minorType"] as? String)
            for (key, label) in Self.batteryKeys {
                guard let text = info[key] as? String,
                      let percent = Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "% "))),
                      (0...100).contains(percent) else { continue }
                device.batteries.append(.init(label: label, level: percent / 100))
            }
            sample.connected.append(device)
        }
        sample.paired = devices(report["device_not_connected"]).map(\.name)
        return sample
    }

    /// The report lists devices as an array of single-entry dictionaries keyed by name.
    private static func devices(_ value: Any?) -> [(name: String, info: [String: Any])] {
        (value as? [[String: Any]] ?? []).flatMap { entry in
            entry.compactMap { name, info in
                (info as? [String: Any]).map { (name.replacingOccurrences(of: "\u{00a0}", with: " "), $0) }
            }
        }
    }
}
