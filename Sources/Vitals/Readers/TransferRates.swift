import Foundation

/// Cumulative kernel counters for one disk (read/write) or interface (down/up).
typealias ByteCounters = (input: UInt64, output: UInt64)

struct TransferRates<Device: Hashable> {
    private var previous: [Device: ByteCounters] = [:]
    private var lastRead: TimeInterval?
    private(set) var session: ByteCounters = (0, 0)

    /// A numeric delta may still cover only part of the current set of devices.
    /// Charts and labels require a consecutive, comparable pair of snapshots.
    private(set) var hasRates = false

    mutating func resetBaseline() {
        previous.removeAll()
        lastRead = nil
        hasRates = false
    }

    /// Only count a device present in consecutive snapshots. A newly connected
    /// device may already have gigabytes on its counters. A decrease is a reset.
    mutating func update(_ counters: [Device: ByteCounters], at uptime: TimeInterval)
        -> (input: Double, output: Double) {
        defer {
            previous = counters
            lastRead = uptime
        }
        hasRates = false
        guard let lastRead else { return (0, 0) }
        var comparable = !counters.isEmpty && previous.count == counters.count
        var input: UInt64 = 0, output: UInt64 = 0
        for (device, now) in counters {
            guard let old = previous[device] else {
                comparable = false
                continue
            }
            if now.input < old.input || now.output < old.output { comparable = false }
            if now.input >= old.input { input += now.input - old.input }
            if now.output >= old.output { output += now.output - old.output }
        }
        session.input += input
        session.output += output
        let elapsed = uptime - lastRead
        guard elapsed > 0, elapsed < SamplingState.deadline else { return (0, 0) }
        hasRates = comparable
        return (Double(input) / elapsed, Double(output) / elapsed)
    }
}
