import Foundation

enum Format {
    static func percent(_ fraction: Double) -> String {
        // Converting NaN or infinity to Int would crash, and a sensor can return either.
        guard let percent = Int(exactly: (fraction * 100).rounded()) else { return "—" }
        return "\(percent)%"
    }

    static var usesFahrenheit: Bool {
        UserDefaults.standard.bool(forKey: SettingsKey.useFahrenheit)
    }

    /// Sensors report Celsius; convert only for display.
    private static func displayDegrees(_ celsius: Double) -> Double {
        usesFahrenheit ? celsius * 9 / 5 + 32 : celsius
    }

    /// Compact form for the menu bar and island: "64°"
    static func temperature(_ celsius: Double?) -> String {
        guard let celsius, let degrees = Int(exactly: displayDegrees(celsius).rounded()) else { return "—" }
        return "\(degrees)°"
    }

    /// With the unit: "64 °C" or "147 °F"
    static func temperatureWithUnit(_ celsius: Double) -> String {
        guard let degrees = Int(exactly: displayDegrees(celsius).rounded()) else { return "—" }
        return "\(degrees) °\(usesFahrenheit ? "F" : "C")"
    }

    static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }

    static func storage(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    /// "1.2 MB/s"
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite else { return "—" }
        let (value, unit) = scaled(bytesPerSecond)
        return "\(value) \(unit)B/s"
    }

    /// Short form for the menu bar: "1.2M"
    static func compactRate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite else { return "—" }
        let (value, unit) = scaled(bytesPerSecond)
        return "\(value)\(unit.isEmpty ? "B" : unit)"
    }

    static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        guard let total = Int(exactly: seconds.rounded(.down)), total >= 0 else { return "—" }
        let days = total / 86_400, hours = (total % 86_400) / 3600, minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    private static func scaled(_ bytes: Double) -> (String, String) {
        let units = ["", "K", "M", "G", "T"]
        var value = max(0, bytes)
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        // Decide on decimals after rounding, so 99.96 reads "100", not "100.0".
        let oneDecimal = String(format: "%.1f", value)
        let text = index == 0 || value >= 100 || oneDecimal.count > 4
            ? String(format: "%.0f", value)
            : oneDecimal
        return (text, units[index])
    }
}
