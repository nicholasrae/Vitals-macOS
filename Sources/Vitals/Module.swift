import SwiftUI

/// The things Vitals can show as a menu-bar item.
enum Module: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, disk, network, battery, sensors, bluetooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .network: "Network"
        case .battery: "Battery"
        case .sensors: "Sensors & fans"
        case .bluetooth: "Bluetooth"
        }
    }

    /// For tight spaces such as overview rows.
    var shortTitle: String { self == .sensors ? "Sensors" : title }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "square.stack.3d.up"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .network: "network"
        case .battery: "battery.75percent"
        case .sensors: "thermometer.medium"
        case .bluetooth: "dot.radiowaves.left.and.right"
        }
    }

    /// The icon in the menu bar, which for the battery follows the charge.
    func liveSymbol(_ monitor: Monitor) -> String {
        self == .battery && !monitor.isStale ? batterySymbol(monitor.battery ?? BatterySample()) : symbol
    }

    /// The disk label is capacity, sampled independently from disk throughput.
    func isStale(_ monitor: Monitor) -> Bool {
        switch self {
        case .disk: monitor.volumesAreStale
        case .bluetooth: monitor.bluetoothIsStale
        default: monitor.isStale
        }
    }

    /// The short live value shown in the menu bar.
    func reading(_ monitor: Monitor) -> String {
        guard !isStale(monitor) else { return "—" }
        switch self {
        case .cpu:
            return monitor.cpu.hasUsage ? Format.percent(monitor.cpu.total) : "—"
        case .gpu:
            return monitor.gpu.gpus.isEmpty ? "—" : Format.percent(monitor.gpu.utilization)
        case .memory:
            return monitor.memory.reading
        case .disk:
            return monitor.disk.root.map { Format.percent($0.usedFraction) } ?? "—"
        case .network:
            return "↓\(Format.compactRate(monitor.network.downRate)) ↑\(Format.compactRate(monitor.network.upRate))"
        case .battery:
            return monitor.battery.map { Format.percent($0.level) } ?? "—"
        case .sensors:
            return Format.temperature(monitor.sensors?.headlineTemperature)
        case .bluetooth:
            // Lowest battery among connected devices, or how many are connected.
            guard let bluetooth = monitor.bluetooth else { return "—" }
            guard bluetooth.isOn else { return "Off" }
            if let lowest = bluetooth.lowestBattery { return Format.percent(lowest) }
            return "\(bluetooth.connected.count)"
        }
    }

    /// The reading as VoiceOver should speak it.
    func spokenReading(_ monitor: Monitor) -> String {
        guard !isStale(monitor) else { return "\(title), out of date" }
        return switch self {
        case .network:
            "\(title), download \(Format.rate(monitor.network.downRate)), upload \(Format.rate(monitor.network.upRate))"
        case .sensors:
            "\(title), \(monitor.sensors?.headlineTemperature.map(Format.temperatureWithUnit) ?? "no reading")"
        default:
            "\(title), \(reading(monitor))"
        }
    }

    /// Recent values for a small chart, with a fixed top for percentages.
    func history(_ monitor: Monitor) -> (values: [Double], ceiling: Double?)? {
        guard !monitor.isStale else { return nil }
        return switch self {
        case .cpu: (monitor.cpuHistory, 1)
        case .gpu: (monitor.gpuHistory, 1)
        case .memory: (monitor.memoryHistory, 1)
        case .network: (monitor.downHistory, nil)
        case .disk: (zip(monitor.readHistory, monitor.writeHistory).map(+), nil)
        case .sensors: (monitor.temperatureHistory, 110)
        case .battery, .bluetooth: nil
        }
    }

    var tint: Color {
        switch self {
        case .cpu: ModuleTint.cpu
        case .gpu: ModuleTint.gpu
        case .memory: ModuleTint.memory
        case .disk: ModuleTint.disk
        case .network: ModuleTint.network
        case .battery: ModuleTint.battery
        case .sensors: ModuleTint.sensors
        case .bluetooth: ModuleTint.bluetooth
        }
    }

    /// Menu-bar order: the two pinned modules first, then the rest in their usual order.
    /// macOS keeps the first items visible longest when the menu bar runs out of room.
    static func ordered(first: String, second: String) -> [Module] {
        var pinned: [Module] = []
        for raw in [first, second] {
            if let module = Module(rawValue: raw), !pinned.contains(module) { pinned.append(module) }
        }
        return pinned + allCases.filter { !pinned.contains($0) }
    }
}

/// The menu and Settings use the same fallbacks while optional hardware is unavailable.
/// Only an explicit picker change saves new pins.
struct MenuBarLayout {
    let modules: [Module]
    let order: [Module]
    let pins: [Module]
    let usesCombinedItem: Bool

    init(modules: [Module], first: String, second: String, combined: Bool) {
        self.modules = modules
        order = Module.ordered(first: first, second: second)
        pins = Array(order.filter(modules.contains).prefix(2))
        // Keep Settings and Quit reachable even if the only enabled reader drops out.
        usesCombinedItem = combined || modules.isEmpty
    }

    /// Choosing the other visible reading swaps the two positions.
    func selecting(_ module: Module, at index: Int) -> [Module] {
        guard pins.indices.contains(index), modules.contains(module) else { return pins }
        var result = pins
        if let other = pins.firstIndex(of: module) {
            result.swapAt(index, other)
        } else {
            result[index] = module
        }
        return result
    }
}
