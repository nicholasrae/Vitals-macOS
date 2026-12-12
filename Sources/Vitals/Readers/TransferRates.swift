import Foundation

/// Cumulative kernel counters for one disk (read/write) or interface (down/up).
typealias ByteCounters = (input: UInt64, output: UInt64)

struct TransferRates<Device: Hashable> {
    private var previous: [Device: ByteCounters] = [:]
    private var lastRead: TimeInterval?
    private(set) var session: ByteCounters = (0, 0)

    /// Only count a device present in consecutive snapshots. A newly connected
    /// device may already have gigabytes on its counters. A decrease is a reset.
    mutating func update(_ counters: [Device: ByteCounters], at uptime: TimeInterval)
        -> (input: Double, output: Double) {
        defer {
            previous = counters
            lastRead = uptime
        }
        guard let lastRead else { return (0, 0) }
        var input: UInt64 = 0, output: UInt64 = 0
        for (device, now) in counters {
            guard let old = previous[device] else { continue }
            if now.input >= old.input { input += now.input - old.input }
            if now.output >= old.output { output += now.output - old.output }
        }
        session.input += input
        session.output += output
        let elapsed = uptime - lastRead
        guard elapsed > 0 else { return (0, 0) }
        return (Double(input) / elapsed, Double(output) / elapsed)
    }
}
