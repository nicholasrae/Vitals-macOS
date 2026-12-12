import Foundation
import IOKit

/// Minimal client for the System Management Controller, which exposes
/// temperature, voltage, power and fan sensors as four-character keys.
public final class SMC {
    public struct Key {
        public var name: String
        public var code: UInt32
        public var type: String
        public var size: UInt32
    }

    private typealias Bytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    // Mirrors the kernel's SMCParamStruct (80 bytes).
    private struct Version {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }
    private struct PLimitData {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    }
    private struct KeyInfo {
        var dataSize: UInt32 = 0, dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }
    private struct Param {
        var key: UInt32 = 0
        var vers = Version()
        var pLimitData = PLimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private enum Command: UInt8 {
        case readBytes = 5, readIndex = 8, readKeyInfo = 9
        #if !MONITORING_ONLY
        case writeBytes = 6
        #endif
    }

    private var connection: io_connect_t = 0

    public init?() {
        guard MemoryLayout<Param>.stride == 80 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit {
        IOServiceClose(connection)
    }

    /// Every key the controller exposes. Slow (thousands of calls) — do it once.
    public func allKeys() -> [Key] {
        // A corrupt count must not trap on conversion or trigger billions of calls.
        guard let countKey = key(named: "#KEY"), let value = read(countKey),
              let count = UInt16(exactly: value) else { return [] }
        var keys: [Key] = []
        for index in 0..<UInt32(count) {
            var input = Param()
            input.data8 = Command.readIndex.rawValue
            input.data32 = index
            guard let output = call(input) else { continue }
            if let key = key(code: output.key) { keys.append(key) }
        }
        return keys
    }

    public func key(named name: String) -> Key? {
        guard name.utf8.count == 4 else { return nil }
        return key(code: name.utf8.reduce(0) { $0 << 8 | UInt32($1) })
    }

    /// Fan keys such as F0Ac have room for one decimal index. A missing or
    /// malformed count is different from a controller reporting zero fans.
    public static func fanCount(_ value: Double?) -> Int? {
        guard let value, let count = Int(exactly: value), (0...10).contains(count) else { return nil }
        return count
    }

    /// Keep both the reader and the helper within the range of a 16-bit RPM reading.
    public static let fanRPMRange = 0...Double(UInt16.max)

    /// Vitals requests whole RPM. Round inward so that even fractional hardware
    /// limits are respected. A missing minimum must never be mistaken for zero.
    public static func fanLimits(minimum: Double?, maximum: Double?) -> ClosedRange<Double>? {
        guard let minimum, let maximum,
              fanRPMRange.contains(minimum), fanRPMRange.contains(maximum),
              minimum.rounded(.up) < maximum.rounded(.down) else { return nil }
        return minimum.rounded(.up)...maximum.rounded(.down)
    }

    /// Reads a key and decodes the common numeric encodings.
    public func read(_ key: Key) -> Double? {
        guard (1...32).contains(key.size) else { return nil }
        var input = Param()
        input.key = key.code
        input.keyInfo.dataSize = key.size
        input.data8 = Command.readBytes.rawValue
        guard let output = call(input) else { return nil }
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(key.size))) }
        return Self.decode(bytes, type: key.type)
    }

    /// Decodes a key's raw bytes by its four-character type.
    public static func decode(_ bytes: [UInt8], type: String) -> Double? {
        switch type {
        case "flt " where bytes.count == 4:
            // Little-endian on Apple silicon.
            let value = Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8
                              | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
            return value.isFinite ? Double(value) : nil
        case "ui8 " where bytes.count == 1:
            return Double(bytes[0])
        case "ui16" where bytes.count == 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32" where bytes.count == 4:
            return Double(bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        case "ioft" where bytes.count == 8:
            // Little-endian 48.16 fixed point.
            let raw = bytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return Double(raw) / 65_536
        default:
            // Fixed point, e.g. "sp78" (signed, 8 fraction bits) or "fpe2" (unsigned, 2).
            guard bytes.count == 2, type.count == 4,
                  type.hasPrefix("sp") || type.hasPrefix("fp"),
                  let fractionBits = Int(String(type.suffix(1)), radix: 16) else { return nil }
            let raw = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            let scale = Double(1 << fractionBits)
            return type.hasPrefix("sp") ? Double(Int16(bitPattern: raw)) / scale : Double(raw) / scale
        }
    }

    #if !MONITORING_ONLY
    /// Writes a number using the key's own encoding. Fails unless the process runs as root.
    public func write(_ key: Key, value: Double) -> Bool {
        guard let bytes = Self.encode(value, type: key.type) else { return false }
        return write(key, bytes: bytes)
    }

    /// Encodes a number for writing; nil for types Vitals never writes.
    public static func encode(_ value: Double, type: String) -> [UInt8]? {
        guard value.isFinite else { return nil }
        switch type {
        case "flt ":
            let float = Float(value)
            guard float.isFinite else { return nil }
            let bits = float.bitPattern
            return [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)]
        case "ui8 ":
            return [UInt8(max(0, min(255, value)))]
        case "ui16":
            let raw = UInt16(max(0, min(65_535, value)))
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        case "fpe2":
            let raw = UInt16(max(0, min(16_383, value))) << 2
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        default:
            return nil
        }
    }

    public func write(_ key: Key, bytes: [UInt8]) -> Bool {
        guard bytes.count == Int(key.size), bytes.count <= 32 else { return false }
        var input = Param()
        input.key = key.code
        input.keyInfo.dataSize = key.size
        input.data8 = Command.writeBytes.rawValue
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: bytes) }
        return call(input) != nil
    }
    #endif

    private func key(code: UInt32) -> Key? {
        var input = Param()
        input.key = code
        input.data8 = Command.readKeyInfo.rawValue
        guard let output = call(input), output.keyInfo.dataSize > 0 else { return nil }
        return Key(name: Self.string(code), code: code,
                   type: Self.string(output.keyInfo.dataType), size: output.keyInfo.dataSize)
    }

    private func call(_ input: Param) -> Param? {
        var input = input
        var output = Param()
        var outputSize = MemoryLayout<Param>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride,
                                               &output, &outputSize)
        guard result == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    private static func string(_ code: UInt32) -> String {
        String(bytes: [UInt8(code >> 24 & 0xFF), UInt8(code >> 16 & 0xFF),
                       UInt8(code >> 8 & 0xFF), UInt8(code & 0xFF)], encoding: .ascii) ?? ""
    }
}
