import AppKit
import SwiftUI

/// One distinct hue per module. Red is kept for warnings (hot, full, low), so no
/// module uses it as its everyday colour.
enum ModuleTint {
    static let cpu = Color.blue
    static let memory = Color.purple
    static let disk = Color.brown
    static let network = Color.teal
    /// Outgoing data, both network upload and disk write.
    static let upload = Color.pink
    static let battery = Color.green
    static let gpu = Color.indigo
    static let sensors = Color.orange
    static let bluetooth = Color.cyan
}

/// The same history as the plot, including startup and interval changes.
private func historySummary(_ values: [Double]) -> String? {
    guard values.count > 1, let peak = values.max() else { return nil }
    let average = values.reduce(0, +) / Double(values.count)
    return "Avg \(Format.percent(average))  ·  Peak \(Format.percent(peak))"
}

// MARK: - CPU

struct CPUPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let cpu = monitor.cpu
        PopoverScaffold(title: "CPU", symbol: "cpu", headline: Module.cpu.reading(monitor),
                        tint: ModuleTint.cpu, stale: monitor.isStale) {
            Card(title: "Usage", detail: historySummary(monitor.cpuHistory)) {
                Sparkline(values: monitor.cpuHistory, color: ModuleTint.cpu, ceiling: 1)
                    .frame(height: 56)
            }
            if cpu.hasUsage {
                Card(title: "\(cpu.perCore.count) Cores") {
                    CoreBars(loads: cpu.perCore, color: ModuleTint.cpu)
                        .frame(height: 32)
                }
            } else {
                Card {
                    Text("Waiting for CPU readings…").font(.callout).foregroundStyle(.secondary)
                }
            }
            Card {
                if cpu.hasUsage {
                    StatRow(label: "User", value: Format.percent(cpu.user), color: ModuleTint.cpu)
                    StatRow(label: "System", value: Format.percent(cpu.system), color: .orange)
                    StatRow(label: "Idle", value: Format.percent(cpu.idle), color: .gray)
                    Divider()
                }
                StatRow(label: "Load average",
                        value: cpu.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  "))
                StatRow(label: "Uptime", value: Format.uptime(cpu.uptime))
            }
            Card(title: "Top Processes", detail: "100% = one core") {
                ProcessList(entries: monitor.processes?.topCPU) { String(format: "%.1f%%", $0.cpu) }
            }
        }
    }
}

// MARK: - GPU

struct GPUPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let gpu = monitor.gpu
        PopoverScaffold(title: "GPU", symbol: "square.stack.3d.up",
                        headline: Format.percent(gpu.utilization), tint: ModuleTint.gpu, stale: monitor.isStale) {
            Card(title: "Utilization", detail: historySummary(monitor.gpuHistory)) {
                Sparkline(values: monitor.gpuHistory, color: ModuleTint.gpu, ceiling: 1)
                    .frame(height: 56)
            }
            ForEach(gpu.gpus) { info in
                Card(title: info.name) {
                    StatRow(label: "Utilization", value: Format.percent(info.utilization), color: ModuleTint.gpu)
                    if let renderer = info.renderer {
                        StatRow(label: "Renderer", value: Format.percent(renderer))
                    }
                    if let tiler = info.tiler {
                        StatRow(label: "Tiler", value: Format.percent(tiler))
                    }
                    if let memory = info.memoryInUse {
                        StatRow(label: "Memory in use", value: Format.memory(memory))
                    }
                    if let budget = info.memoryBudget {
                        StatRow(label: "Metal memory budget", value: Format.memory(budget))
                    }
                    if let cores = info.cores {
                        StatRow(label: "GPU cores", value: "\(cores)")
                    }
                }
            }
            if let temperature = monitor.sensors?.gpuTemperature {
                Card {
                    StatRow(label: "Temperature", value: Format.temperatureWithUnit(temperature))
                }
            }
        }
    }
}

// MARK: - Sensors

struct SensorsPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let sensors = monitor.sensors ?? SensorSample()
        PopoverScaffold(title: "Sensors", symbol: "thermometer.medium",
                        headline: sensors.headlineTemperature.map(Format.temperatureWithUnit) ?? "—",
                        tint: ModuleTint.sensors, stale: monitor.isStale) {
            if !sensors.temperatures.isEmpty {
                Card(title: "Temperature") {
                    // Coloured by how hot it is now, so a cool Mac doesn't look alarming.
                    Sparkline(values: monitor.temperatureHistory,
                              color: temperatureColor(sensors.headlineTemperature ?? 0), ceiling: 110)
                        .frame(height: 44)
                    ForEach(sensors.temperatures) { reading in
                        StatRow(label: reading.name,
                                value: Format.temperatureWithUnit(reading.value),
                                color: temperatureColor(reading.peak ?? reading.value),
                                // Only worth showing when one sensor runs noticeably hotter.
                                detail: reading.peak.flatMap { $0 - reading.value >= 2 ? "peak \(Format.temperature($0))" : nil })
                    }
                }
            }
            if !sensors.fans.isEmpty {
                Card(title: "Fans") {
                    ForEach(sensors.fans) { fan in
                        FanRow(fan: fan, label: sensors.fans.count == 1 ? "Fan" : "Fan \(fan.id + 1)")
                    }
                    #if !MONITORING_ONLY
                    FanControls(fans: monitor.isStale ? [] : sensors.fans)
                    #endif
                }
            }
            if !sensors.power.isEmpty {
                Card(title: "Power") {
                    ForEach(sensors.power) { reading in
                        StatRow(label: reading.name, value: String(format: "%.1f W", reading.value))
                    }
                }
            }
            if !sensors.voltages.isEmpty {
                Card(title: "Voltage") {
                    ForEach(sensors.voltages) { reading in
                        StatRow(label: reading.name, value: String(format: "%.2f V", reading.value))
                    }
                }
            }
        }
    }

    private func temperatureColor(_ celsius: Double) -> Color {
        switch celsius {
        case ..<60: .green
        case ..<85: .yellow
        default: .red
        }
    }
}

/// One fan: its live speed, plus a slider in manual mode or its target in curve mode.
struct FanRow: View {
    var fan: FanReading
    var label: String

    #if !MONITORING_ONLY
    @ObservedObject private var controller = FanController.shared
    @EnvironmentObject private var monitor: Monitor
    @State private var sliderValue: Double?
    @State private var pendingApply: DispatchWorkItem?
    #endif

    var body: some View {
        VStack(spacing: 4) {
            // Apple silicon fans stop entirely when the Mac is cool.
            StatRow(label: label, value: fan.rpm < 1 ? "Off" : "\(Int(fan.rpm.rounded())) rpm")
            #if MONITORING_ONLY
            speedBar
            #else
            if controller.mode == .manual, fan.canControl, !monitor.isStale {
                let value = sliderValue ?? controller.targets[fan.id] ?? fan.rpm
                Slider(value: Binding(get: { min(fan.maximum, max(fan.minimum, value)) },
                                      set: { sliderValue = $0; applyLater($0) }),
                       in: fan.minimum...fan.maximum) { editing in
                    // A drag applies when it ends.
                    if !editing, let sliderValue { apply(sliderValue) }
                }
                .controlSize(.small)
                .tint(.cyan)
                .accessibilityLabel("\(label) target speed")
                .accessibilityValue("\(Int(value.rounded())) rpm")
                .onDisappear {
                    pendingApply?.cancel()
                    pendingApply = nil
                    sliderValue = nil
                }
                caption("Target \(Int(value.rounded())) rpm")
            } else {
                speedBar
                if controller.mode == .curve, let target = controller.targets[fan.id] {
                    caption("Curve target \(Int(target)) rpm")
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var speedBar: some View {
        if fan.maximum > 0 {
            UsageBar(label: "\(label) speed within range", fraction: fan.fraction, color: .cyan)
        }
    }

    #if !MONITORING_ONLY
    /// Clicks on the track and arrow keys don't always end with an editing change,
    /// so any change is also applied once the value has settled for a moment.
    private func applyLater(_ rpm: Double) {
        pendingApply?.cancel()
        let work = DispatchWorkItem { apply(rpm) }
        pendingApply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func apply(_ rpm: Double) {
        pendingApply?.cancel()
        pendingApply = nil
        controller.setSpeed(fan: fan.id, rpm: rpm)
        sliderValue = nil
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif
}

#if !MONITORING_ONLY
/// Both entry points explain the scope of the helper before asking macOS for privileges.
struct InstallFanHelperButton: View {
    let title: LocalizedStringKey
    @ObservedObject var controller: FanController
    @State private var confirming = false

    var body: some View {
        Button(title) { confirming = true }
            .disabled(!controller.canInstall || !controller.canManageHelper)
            .alert(controller.updateAvailable ? "Update the fan helper?" : "Install the fan helper?",
                   isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Continue") { controller.install() }
            } message: {
                Text("Fan control is experimental. This administrator-approved helper lets any account on this Mac change fan speeds. Low speeds can increase temperatures. Monitoring works without it. Remove the helper in Settings → Sensors.")
            }
    }
}

struct FanControls: View {
    var fans: [FanReading]

    @ObservedObject private var controller = FanController.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if controller.isWorking {
                ProgressView("Checking fan helper…").controlSize(.small)
            } else if controller.restoreFailed {
                Button("Retry Automatic") { controller.setMode(.automatic) }
                    .disabled(controller.restoring)
            } else if controller.restoring {
                Text("Returning fans to macOS…").font(.caption)
            } else if !fans.contains(where: \.canControl) {
                Text("Fan limits unavailable. Speed control is disabled.").font(.caption)
                if controller.mode != .automatic {
                    Button("Return to Automatic") { controller.setMode(.automatic) }
                }
            } else if controller.isInstalled {
                Picker("Fans", selection: Binding(
                    get: { controller.mode },
                    set: { controller.setMode($0, fans: fans) })) {
                    ForEach(FanController.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(controller.isWorking)
                .labelsHidden()
                .controlSize(.small)

                if controller.mode == .curve {
                    HStack {
                        Text(curveSummary)
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Button("Edit Curve…") {
                            SettingsNavigation.shared.tab = .sensors
                            NSApp.activate()
                            openSettings()
                        }
                        .controlSize(.small)
                        .glassButton()
                    }
                }
            } else {
                InstallFanHelperButton(title: "Enable Fan Control…", controller: controller)
                    .controlSize(.small)
                    .glassButton()
                Text(controller.canInstall
                     ? "Experimental. Monitoring works without the optional fan helper."
                     : "Fan control requires a bundled copy of Vitals.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = controller.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var curveSummary: String {
        let source = controller.curveSource.title
        guard let temperature = controller.curveTemperature else { return "Curve paused · waiting for readings" }
        return "Following \(source) at \(Format.temperatureWithUnit(temperature))"
    }
}
#endif

// MARK: - Memory

struct MemoryPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let memory = monitor.memory
        PopoverScaffold(title: "Memory", symbol: "memorychip",
                        headline: memory.reading, tint: ModuleTint.memory, stale: monitor.isStale) {
            Card(title: "Used", detail: historySummary(monitor.memoryHistory)) {
                Sparkline(values: monitor.memoryHistory, color: ModuleTint.memory, ceiling: 1)
                    .frame(height: 56)
                Text(memory.hasUsage ? "\(Format.memory(memory.used)) of \(Format.memory(memory.total))"
                                     : "Waiting for memory readings…")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            if memory.hasUsage {
                Card {
                    StackedBar(segments: [
                        (Double(memory.app), ModuleTint.memory),
                        (Double(memory.wired), .orange),
                        (Double(memory.compressed), .yellow),
                        (Double(memory.cached), .gray),
                        (Double(memory.free), .green),
                    ])
                    .frame(height: 8)
                    .accessibilityLabel("Memory use")
                    .accessibilityValue("\(Format.percent(memory.usedFraction)) used")
                    StatRow(label: "App", value: Format.memory(memory.app), color: ModuleTint.memory)
                    StatRow(label: "Wired", value: Format.memory(memory.wired), color: .orange)
                    StatRow(label: "Compressed", value: Format.memory(memory.compressed), color: .yellow)
                    StatRow(label: "Cached files", value: Format.memory(memory.cached), color: .gray)
                    StatRow(label: "Free", value: Format.memory(memory.free), color: .green)
                    Divider()
                    StatRow(label: "Swap used", value: Format.memory(memory.swapUsed))
                    StatRow(label: "Pressure", value: memory.pressure.rawValue, color: pressureColor(memory.pressure))
                }
            }
            Card(title: "Top Processes", detail: "Resident memory") {
                ProcessList(entries: monitor.processes?.topMemory) { Format.memory($0.memory) }
            }
        }
    }

    private func pressureColor(_ pressure: MemorySample.Pressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}

// MARK: - Disk

struct DiskPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let disk = monitor.disk
        PopoverScaffold(title: "Disk", symbol: "internaldrive",
                        headline: Module.disk.reading(monitor), tint: ModuleTint.disk, stale: monitor.isStale) {
            Card(title: "Volumes") {
                if monitor.volumesAreStale {
                    Label("Volume sizes are out of date", systemImage: "clock.badge.exclamationmark")
                        .font(.callout).foregroundStyle(.orange)
                } else if disk.volumes.isEmpty {
                    Text(monitor.didReadVolumes ? "Volume information unavailable" : "Reading volume sizes…")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(monitor.volumesAreStale ? [] : disk.volumes) { volume in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(volume.name).lineLimit(1)
                            Spacer()
                            Text("\(Format.storage(volume.available)) free")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        UsageBar(label: "\(volume.name) space used", fraction: volume.usedFraction,
                                 color: volume.usedFraction > 0.9 ? .red : ModuleTint.disk)
                        Text("\(Format.storage(volume.used)) of \(Format.storage(volume.total)) used")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            Card(title: "Activity") {
                RateChart(first: monitor.readHistory, firstColor: ModuleTint.disk,
                          second: monitor.writeHistory, secondColor: ModuleTint.upload)
                    .frame(height: 44)
                StatRow(label: "Read", value: Format.rate(disk.readRate), color: ModuleTint.disk)
                StatRow(label: "Write", value: Format.rate(disk.writeRate), color: ModuleTint.upload)
            }
        }
    }
}

// MARK: - Network

struct NetworkPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let network = monitor.network
        PopoverScaffold(title: "Network", symbol: "network",
                        headline: "↓ " + Format.rate(network.downRate), tint: ModuleTint.network, stale: monitor.isStale) {
            Card(title: "Throughput") {
                RateChart(first: monitor.downHistory, firstColor: ModuleTint.network,
                          second: monitor.upHistory, secondColor: ModuleTint.upload)
                    .frame(height: 56)
                StatRow(label: "Download", value: Format.rate(network.downRate), color: ModuleTint.network)
                StatRow(label: "Upload", value: Format.rate(network.upRate), color: ModuleTint.upload)
            }
            Card(title: "Since \(AppIdentity.name) opened") {
                StatRow(label: "Downloaded", value: Format.storage(network.sessionDown))
                StatRow(label: "Uploaded", value: Format.storage(network.sessionUp))
            }
            Card(title: "Connection") {
                StatRow(label: "Interface", value: network.interface ?? "—")
                StatRow(label: "Local IP", value: network.address ?? "Not connected")
            }
        }
    }
}

// MARK: - Bluetooth

struct BluetoothPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let bluetooth = monitor.bluetooth ?? BluetoothSample()
        PopoverScaffold(title: "Bluetooth", symbol: "dot.radiowaves.left.and.right",
                        headline: bluetooth.isOn ? "\(bluetooth.connected.count) connected" : "Off",
                        tint: ModuleTint.bluetooth, stale: monitor.bluetoothIsStale) {
            Card(title: "Connected") {
                if bluetooth.connected.isEmpty {
                    Text(bluetooth.isOn ? "No devices connected" : "Bluetooth is turned off")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(bluetooth.connected) { device in
                    VStack(alignment: .leading, spacing: 5) {
                        Label(device.name, systemImage: device.symbol)
                            .font(.callout).lineLimit(1)
                        ForEach(device.batteries) { battery in
                            HStack(spacing: 8) {
                                Text(battery.label)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .leading)
                                    .accessibilityHidden(true)
                                UsageBar(label: "\(device.name) \(battery.label) charge", fraction: battery.level,
                                         color: battery.level < 0.2 ? .red : ModuleTint.battery)
                                Text(Format.percent(battery.level))
                                    .font(.caption).monospacedDigit()
                                    .frame(width: 36, alignment: .trailing)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            if !bluetooth.paired.isEmpty {
                Card(title: "Not Connected") {
                    ForEach(Array(bluetooth.paired.enumerated()), id: \.offset) { _, name in
                        Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }
}

// MARK: - Battery

struct BatteryPopover: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let battery = monitor.battery ?? BatterySample()
        PopoverScaffold(title: "Battery", symbol: batterySymbol(battery),
                        headline: Format.percent(battery.level), tint: ModuleTint.battery, stale: monitor.isStale) {
            Card(title: "Charge") {
                UsageBar(label: "Battery charge", fraction: battery.level,
                         color: battery.level < 0.2 ? .red : ModuleTint.battery)
                StatRow(label: "Status", value: status(battery))
                if let minutes = battery.minutesRemaining {
                    StatRow(label: battery.isCharging ? "Time to full" : "Time remaining",
                            value: Format.duration(minutes: minutes))
                }
                StatRow(label: "Power source", value: battery.onACPower ? "Power adapter" : "Battery")
            }
            Card(title: "Health") {
                if let health = battery.health {
                    StatRow(label: "Maximum capacity", value: Format.percent(health))
                }
                if let cycles = battery.cycleCount {
                    StatRow(label: "Cycle count", value: "\(cycles)")
                }
                // Newer Macs don't report it with the battery; the SMC's battery sensor does.
                if let temperature = battery.temperature
                    ?? monitor.sensors?.temperatures.first(where: { $0.name == "Battery" })?.value {
                    StatRow(label: "Temperature", value: Format.temperatureWithUnit(temperature))
                }
                if let watts = battery.watts {
                    StatRow(label: "Power", value: String(format: "%+.1f W", watts))
                }
            }
        }
    }

    private func status(_ battery: BatterySample) -> String {
        if battery.isCharging { return "Charging" }
        if battery.onACPower { return battery.level >= 0.99 ? "Fully charged" : "Not charging" }
        return "On battery"
    }
}

func batterySymbol(_ battery: BatterySample) -> String {
    if battery.isCharging || battery.onACPower { return "battery.100percent.bolt" }
    switch battery.level {
    case ..<0.13: return "battery.0percent"
    case ..<0.38: return "battery.25percent"
    case ..<0.63: return "battery.50percent"
    case ..<0.88: return "battery.75percent"
    default: return "battery.100percent"
    }
}

/// Two rate series on one scale, labelled with the peak so a blip and a burst don't
/// look the same. A floor keeps idle noise from filling the chart.
struct RateChart: View {
    var first: [Double]
    var firstColor: Color
    var second: [Double]
    var secondColor: Color

    var body: some View {
        let peak = max(first.max() ?? 0, second.max() ?? 0)
        let ceiling = max(peak, 10_000)
        VStack(alignment: .trailing, spacing: 2) {
            // Above the plot rather than on it, so it never covers the lines.
            Text(peak > 0 ? "peak \(Format.rate(peak))" : " ")
                .font(.caption2).monospacedDigit()
                .foregroundStyle(.tertiary)
            ZStack {
                Sparkline(values: first, color: firstColor, ceiling: ceiling)
                Sparkline(values: second, color: secondColor, ceiling: ceiling, filled: false)
            }
        }
    }
}

/// A single bar split into coloured parts, in proportion.
struct StackedBar: View {
    var segments: [(value: Double, color: Color)]

    var body: some View {
        Canvas { context, size in
            let total = segments.map(\.value).reduce(0, +)
            guard total > 0 else { return }
            context.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2))
            var x: CGFloat = 0
            for segment in segments where segment.value > 0 {
                let width = size.width * CGFloat(segment.value / total)
                context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                             with: .color(segment.color))
                x += width
            }
        }
    }
}
