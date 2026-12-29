import Foundation

/// The chart holds a fixed number of samples. Explanations need elapsed time
/// instead, including when the user changes the refresh interval mid-session.
struct TrendWindow {
    struct Point {
        let time: TimeInterval
        let value: Double
    }
    private(set) var points: [Point] = []

    mutating func append(_ value: Double?, at time: TimeInterval) {
        guard let value, value.isFinite, time.isFinite else {
            points.removeAll()
            return
        }
        if let previous = points.last, time <= previous.time || time - previous.time >= SamplingState.deadline {
            points.removeAll()
        }
        points.append(Point(time: time, value: value))
        // Keep one sample bracketing the start of the window. The cap also
        // covers a burst of manual refresh-interval changes.
        while points.count > 320 || (points.count > 1 && points[1].time <= time - 300) {
            points.removeFirst()
        }
    }

    var fiveMinutesAgo: Double? {
        guard let first = points.first, let last = points.last, last.time - first.time >= 300 else { return nil }
        return first.value
    }

    func sustained(for duration: TimeInterval, above threshold: Double) -> Bool {
        guard let latest = points.last else { return false }
        for point in points.reversed() {
            if point.value < threshold { return false }
            if latest.time - point.time >= duration { return true }
        }
        return false
    }

    /// Time-weighted rate for the minute before the latest ten seconds.
    /// Each rate describes the interval ending at that sample.
    var priorWriteRate: Double? {
        guard let last = points.last, let first = points.first, last.time - first.time >= 70 else { return nil }
        let end = last.time - 10
        var bytes = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let seconds = min(b.time, end) - max(a.time, end - 60)
            if seconds > 0 { bytes += seconds * b.value }
        }
        return bytes / 60
    }
}

struct OverviewTrends {
    var cpu = TrendWindow()
    var swap = TrendWindow()
    var writes = TrendWindow()
    var temperature = TrendWindow()

    mutating func reset(_ module: Module) {
        switch module {
        case .cpu: cpu = TrendWindow()
        case .memory: swap = TrendWindow()
        case .disk: writes = TrendWindow()
        case .sensors: temperature = TrendWindow()
        default: break
        }
    }
}

/// One verifiable observation. The expanded copy explains the measurement,
/// never inferring a cause from processes sampled after an event.
struct OverviewSummary {
    enum Kind { case pressure, missing, stale, cpu, disk, temperature, peak, memory, current }
    let kind: Kind
    let module: Module
    let title: String
    let detail: String
    let evidence: String

    private init(_ kind: Kind, _ module: Module, _ title: String, _ detail: String, _ evidence: String) {
        self.kind = kind
        self.module = module
        self.title = title
        self.detail = detail
        self.evidence = evidence
    }

    /// Evaluated only by Overview. Never poll for a process list here.
    static func make(_ monitor: Monitor, modules: [Module]) -> Self? {
        let memory = monitor.memory
        let trends = monitor.trends
        let hasMemory = modules.contains(.memory)
        let hasCPU = modules.contains(.cpu)
        if hasMemory, !monitor.isStale(.memory), let pressure = memory.pressure, pressure != .normal {
            let message = pressure == .critical ? "Memory pressure is critical" : "Memory pressure is elevated"
            let explanation = "macOS reports \(pressure.rawValue.lowercased()) pressure. Open Memory to check recent process sizes."
            if let swap = memory.swapUsed, let baseline = trends.swap.fiveMinutesAgo, Double(swap) > baseline {
                let initial = UInt64(baseline)
                let delta = Format.memory(swap - initial)
                let history = "Swap went from \(Format.memory(initial)) to \(Format.memory(swap))."
                return Self(.pressure, .memory, message, "Swap grew by \(delta) in about 5 min.",
                            "\(history) \(explanation)")
            }
            let detail = memory.swapUsed.map { "Swap in use now · \(Format.memory($0))" } ?? "Swap usage is unavailable."
            return Self(.pressure, .memory, message, detail, explanation)
        }

        if let stale = modules.first(where: { $0.isStale(monitor) || monitor.isStale($0) }) {
            let name = stale == .disk && !monitor.volumesAreStale ? "Disk activity" : stale.shortTitle
            return Self(.stale, stale, "\(name) is out of date", "Waiting for a fresh reading.",
                        "This reading has stopped updating. Other resources can still refresh independently.")
        }
        if hasMemory, memory.pressure == nil || memory.swapUsed == nil || !memory.hasUsage {
            let missing = [memory.pressure == nil ? "pressure" : nil,
                           memory.swapUsed == nil ? "swap" : nil, !memory.hasUsage ? "usage" : nil].compactMap { $0 }
            let fields = ListFormatter.localizedString(byJoining: missing)
            return Self(.missing, .memory, "Memory data is incomplete", "Waiting for \(fields).",
                        "Memory use alone cannot tell you whether macOS is under pressure.")
        }
        if hasCPU, !monitor.cpu.hasUsage {
            return Self(.missing, .cpu, "Waiting for CPU activity", "Two readings are needed to measure use.",
                        "Usage is calculated from changes in CPU time across all cores.")
        }
        let current = Format.percent(monitor.cpu.total)
        if hasCPU, monitor.cpu.total >= 0.75, trends.cpu.sustained(for: 10, above: 0.65) {
            return Self(.cpu, .cpu, "CPU activity is high", "\(current) now across all cores.",
                        "Each sample was at least 65% over the last 10 seconds. Open CPU for recent process activity.")
        }
        if modules.contains(.disk), monitor.disk.hasRates, let prior = trends.writes.priorWriteRate,
           trends.writes.sustained(for: 10, above: max(25_000_000, prior * 4)) {
            return Self(.disk, .disk, "Disk writes have increased", "\(Format.rate(monitor.disk.writeRate)) now.",
                        "Writes averaged \(Format.rate(prior)) in the minute before this 10-second stretch. Rates cover local drives.")
        }
        if modules.contains(.sensors), let reading = monitor.sensors?.headlineReading,
           let initial = trends.temperature.fiveMinutesAgo, reading.value - initial >= 10 {
            return Self(.temperature, .sensors, "\(reading.name) temperature has risen",
                        "\(Format.temperatureWithUnit(initial)) to \(Format.temperatureWithUnit(reading.value)) in about 5 min.",
                        "This compares the same sensor group. Temperature alone cannot show whether your Mac is slowing down.")
        }
        if hasCPU, monitor.cpu.total < 0.35,
           let last = trends.cpu.points.last, let first = trends.cpu.points.first, last.time - first.time >= 10,
           let peak = trends.cpu.points.filter({ $0.time >= last.time - 300 }).max(by: { $0.value < $1.value }),
           peak.value >= 0.75 {
            let elapsed = Int(last.time - peak.time)
            let age = elapsed < 60 ? "\(elapsed)s ago" : "about \(Int((Double(elapsed) / 60).rounded())) min ago"
            return Self(.peak, .cpu, "CPU activity has fallen", "\(Format.percent(peak.value)) \(age), \(current) now.",
                        "Vitals does not keep a process history. Recent processes cannot identify what caused that peak.")
        }
        if modules.contains(.disk), !monitor.disk.hasReport {
            return Self(.missing, .disk, "Disk activity unavailable", "Read and write rates are missing.",
                        "Disk capacity is measured separately. A missing rate does not mean the disk is idle.")
        }
        if modules.contains(.network), !monitor.network.hasReport {
            return Self(.missing, .network, "Network data unavailable", "Waiting for interface counters.",
                        "A missing report cannot tell us whether the Mac is connected.")
        }
        if modules.contains(.sensors), monitor.sensors?.headlineTemperature == nil {
            return Self(.missing, .sensors, "Temperature unavailable", "No supported temperature reading.",
                        "The Sensors view shows the measurements available on this Mac.")
        }
        if let waiting = modules.first(where: {
            ($0 == .disk && !monitor.disk.hasRates) || ($0 == .network && monitor.network.hasInterfaces && !monitor.network.hasRates)
        }) {
            return Self(.missing, waiting, "Measuring \(waiting.shortTitle.lowercased()) activity",
                        "Waiting for comparable samples.", "Rates need consecutive readings from the same devices.")
        }
        if hasMemory, hasCPU {
            if memory.usedFraction >= 0.85 {
                return Self(.memory, .memory, "Memory pressure is normal", "\(memory.reading) of memory is in use.",
                            "macOS reports normal pressure. The percentage used alone doesn’t indicate a shortage.")
            }
            return Self(.current, .cpu, "CPU use is \(current)", "Memory pressure is normal.",
                        "CPU use covers all cores. macOS reports memory pressure separately from the percentage used.")
        }
        if hasMemory {
            return Self(.memory, .memory, "Memory pressure is normal", "\(memory.reading) of memory is in use.",
                        "macOS reports memory pressure separately from the percentage used.")
        }
        if hasCPU {
            return Self(.current, .cpu, "CPU use is \(current)", "Across all cores.",
                        "Open CPU for the individual cores and recent process activity.")
        }
        return nil
    }
}
