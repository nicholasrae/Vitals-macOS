import SwiftUI

/// The popover for the combined menu-bar item: an icon tab bar across the top,
/// opening on an overview of every included module.
struct CombinedPopover: View {
    var modules: [Module]

    @EnvironmentObject private var monitor: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Monitor.Page = .overview
    @AppStorage(SettingsKey.developerView) private var developerEnabled = false
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if modules.isEmpty {
                PopoverScaffold(title: AppIdentity.name, symbol: "waveform.path.ecg", headline: "", tint: .gray) {
                    Card(title: "No readings available") {
                        Text("Choose another module in Settings or wait for your readings to return.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                tabBar
                    .padding(.horizontal, 12)
                    .padding(.top, 12)

                switch selection {
                case .developer where developerEnabled:
                    DeveloperView(monitor: monitor).tracksOpenPopover(.developer)
                case let .detail(module) where modules.contains(module):
                    ModulePopover(module: module)
                default:
                    OverviewPopover(modules: modules) { selection = .detail($0) }
                }
            }
        }
        .onChange(of: modules, initial: true) { _, available in
            if case let .detail(module) = selection, !available.contains(module) { selection = .overview }
        }
        .onChange(of: developerEnabled) { _, enabled in
            if !enabled && selection == .developer { selection = .overview }
        }
        .onExitCommand {
            if selection != .overview { selection = .overview }
            else { dismiss() }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            tab(symbol: "square.grid.2x2", help: "Overview", isSelected: selection == .overview) {
                selection = .overview
            }
            ForEach(modules) { module in
                tab(symbol: module.liveSymbol(monitor), help: module.title,
                    isSelected: selection == .detail(module), tint: module.tint) {
                    selection = .detail(module)
                }
            }
            if developerEnabled {
                tab(symbol: "terminal", help: "Developer View", isSelected: selection == .developer, tint: .indigo) {
                    selection = .developer
                }
            }
        }
        .padding(3)
        // Navigation, so this is the one glass surface in the popover: a capsule, like
        // macOS 26's own tab bars, with the selection sliding between tabs.
        .glassBackground(in: Capsule())
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selection)
    }

    private func tab(symbol: String, help: String, isSelected: Bool,
                     tint: Color = .accentColor, action: @escaping () -> Void) -> some View {
        TabButton(symbol: symbol, help: help, isSelected: isSelected, tint: tint,
                  namespace: tabs, action: action)
    }
}

/// One icon in the tab bar, with a faint highlight under the pointer.
private struct TabButton: View {
    var symbol: String
    var help: String
    var isSelected: Bool
    var tint: Color
    var namespace: Namespace.ID
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, minHeight: 29)
                .background {
                    if isSelected {
                        // One pill, shared between tabs, so it slides to the new one.
                        Capsule().fill(tint.opacity(0.18))
                            .matchedGeometryEffect(id: "selection", in: namespace)
                    } else if isHovered {
                        Capsule().fill(.primary.opacity(0.07))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One row per module with its live reading and recent history; clicking a row opens its tab.
struct OverviewPopover: View {
    var modules: [Module]
    var open: (Module) -> Void

    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let summary = OverviewSummary.make(monitor, modules: modules)
        PopoverScaffold(title: "Overview", symbol: "square.grid.2x2", headline: "", tint: .gray,
                        showsHeader: false) {
            HStack {
                Text("Overview").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !monitor.isStale(.cpu), monitor.cpu.uptime > 0 {
                    Label("Uptime \(Format.uptime(monitor.cpu.uptime))", systemImage: "clock")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)

            if let summary {
                SummaryCard(summary: summary) { open(summary.module) }
                    .id(summary.kind)
            }

            Card {
                VStack(spacing: 0) {
                    ForEach(Array(modules.enumerated()), id: \.element) { index, module in
                        if index > 0 { Divider().padding(.leading, 36).padding(.vertical, 2) }
                        OverviewRow(module: module, monitor: monitor,
                                    emphasis: summary?.module == module ? summary?.emphasis : nil) {
                            open(module)
                        }
                    }
                }
            }
        }
        .tracksOpenPopover(.overview)
    }

}

private extension OverviewSummary {
    var emphasis: Color? {
        switch kind {
        case .pressure, .missing, .stale: .orange
        case .cpu, .disk, .temperature, .peak: module.tint
        case .memory, .current: nil
        }
    }
}

/// A stable, two-line observation. The disclosure stays open as values
/// change, and closes when the observation changes subject.
private struct SummaryCard: View {
    let summary: OverviewSummary
    let open: () -> Void
    @State private var expanded = false

    var body: some View {
        let tint = summary.emphasis ?? Color.accentColor
        VStack(alignment: .leading, spacing: 7) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: summary.kind == .stale ? "clock.badge.exclamationmark" : summary.module.symbol)
                        .foregroundStyle(tint)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.title).font(.callout.weight(.semibold))
                        Text(summary.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(summary.title). \(summary.detail)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hide explanation" : "Show explanation")
            .help(expanded ? "Hide explanation" : "How was this determined?")
            if expanded {
                Divider()
                Text(summary.evidence).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: open) {
                    Label("Open \(summary.module.shortTitle)", systemImage: "arrow.right.circle")
                }
                .buttonStyle(.link)
                .font(.callout.weight(.medium))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.20))
                .allowsHitTesting(false)
        }
    }
}

/// A module's icon, name, recent history and reading. History and reading sit in
/// fixed-width columns so every row's chart lines up.
private struct OverviewRow: View {
    var module: Module
    @ObservedObject var monitor: Monitor
    var emphasis: Color?
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: module.liveSymbol(monitor))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(module.tint)
                    .frame(width: 28, height: 28)
                    .background(module.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(module.shortTitle).font(.callout.weight(.medium))
                    Text(context).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let history = module.history(monitor) {
                        Sparkline(values: history.values, color: module.tint, ceiling: history.ceiling)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: module == .network ? 42 : 58, height: 22)
                reading
                    .font(.body.weight(.semibold))
                    .frame(width: module == .network ? 72 : 56, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((emphasis ?? Color.primary).opacity(isHovered ? 0.12 : emphasis == nil ? 0 : 0.08))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(module.spokenReading(monitor))
        .accessibilityValue(module == .memory ? "" : context)
        .help(module == .disk ? "Used capacity · chart shows combined reads and writes" :
              module == .network ? "Download and upload per second · chart shows downloads" :
              "Open \(module.title) details")
        .accessibilityHint("Shows details")
        .accessibilityAddTraits(.isButton)
    }

    /// Add context to percentages without making the user open each tab.
    private var context: String {
        if module.isStale(monitor) { return "Out of date" }
        switch module {
        case .cpu:
            let count = monitor.cpu.perCore.count
            return !monitor.cpu.hasUsage ? "Sampling…" : "\(count) cores"
        case .gpu:
            return monitor.gpu.gpus.max { $0.utilization < $1.utilization }?.name ?? "Utilization"
        case .memory:
            let memory = monitor.memory
            switch memory.pressure {
            case .critical: return "Critical pressure"
            case .warning: return "Elevated pressure"
            case .normal: return "Normal pressure"
            case nil: return "Pressure unknown"
            }
        case .disk:
            return monitor.disk.root.map { "\(Format.storage($0.available)) free" } ?? "No capacity data"
        case .network:
            if !monitor.network.hasReport { return "Unavailable" }
            return monitor.network.interface ?? (monitor.network.hasInterfaces ? "Physical interfaces" : "No active interfaces")
        case .battery:
            guard let battery = monitor.battery else { return "No reading" }
            if battery.isCharging { return "Charging" }
            if battery.onACPower { return "Power adapter" }
            return battery.minutesRemaining.map { "\(Format.duration(minutes: $0)) left" } ?? "On battery"
        case .sensors:
            return monitor.sensors?.cpuTemperature == nil ? "Warmest group" : "CPU temperature"
        case .bluetooth:
            guard let bluetooth = monitor.bluetooth else { return "Unavailable" }
            guard bluetooth.isOn else { return "Bluetooth off" }
            return bluetooth.lowestBattery == nil ? "Devices connected" : "\(bluetooth.connected.count) connected"
        }
    }

    /// Network has two rates, so they stack in the same column width as one reading.
    @ViewBuilder private var reading: some View {
        if module == .network && !monitor.isStale(.network) && monitor.network.hasRates {
            VStack(alignment: .trailing, spacing: -1) {
                Text("↓" + Format.rate(monitor.network.downRate))
                Text("↑" + Format.rate(monitor.network.upRate))
            }
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .monospacedDigit()
        } else {
            Text(module == .sensors && !module.isStale(monitor)
                 ? monitor.sensors?.headlineTemperature.map(Format.temperatureWithUnit) ?? "—"
                 : module.reading(monitor))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}
