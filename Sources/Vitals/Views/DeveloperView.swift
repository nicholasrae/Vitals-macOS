import SwiftUI

/// Only presented when enabled. The monitor owns visibility and sampling so
/// opening this view never starts a second process scanner or a timer.
struct DeveloperView: View {
    @ObservedObject var monitor: Monitor
    @State private var order: Ranking = .cpu

    private enum Ranking { case cpu, memory }

    var body: some View {
        PopoverScaffold(title: "Developer", symbol: "terminal", headline: "", tint: .indigo) {
            system
            Card(title: "Matched tools", detail: sampleTime) {
                if let sample = monitor.processes, sample.developerSampledAt != nil {
                    if sample.developerIsStale(at: Date()) {
                        message("The process snapshot is out of date.")
                    } else if let groups = sample.developerGroups {
                        if groups.isEmpty {
                            message("No recognized developer tools in this sample.")
                        } else {
                            rankings(groups)
                        }
                    } else {
                        message("Process list unavailable.")
                    }
                } else {
                    ProgressView("Reading processes…").controlSize(.small)
                }
            }
        }
    }

    private var sampleTime: String? {
        monitor.processes?.developerSampledAt?.formatted(date: .omitted, time: .standard)
    }

    private var system: some View {
        Card(title: "Whole Mac") {
            HStack(spacing: 12) {
                StatRow(label: "CPU", value: Module.cpu.reading(monitor), color: ModuleTint.cpu)
                Divider().frame(height: 12)
                StatRow(label: "GPU", value: Module.gpu.reading(monitor), color: ModuleTint.gpu)
            }
            StatRow(label: "Memory pressure", value: monitor.isStale(.memory)
                    ? "Out of date" : monitor.memory.pressure?.rawValue ?? "Unavailable")
            StatRow(label: "Thermal state", value: thermalState)
            StatRow(label: "Local writes", value: writeRate)
            StatRow(label: "Startup disk free", value: freeSpace)
        }
    }

    private var writeRate: String {
        if monitor.isStale(.disk) { return "Out of date" }
        return monitor.disk.hasRates ? Format.rate(monitor.disk.writeRate) : "—"
    }

    private var freeSpace: String {
        if monitor.volumesAreStale { return "Out of date" }
        return monitor.disk.root.map { Format.storage($0.available) } ?? "—"
    }

    private var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unavailable"
        }
    }

    @ViewBuilder
    private func rankings(_ groups: [DeveloperGroup]) -> some View {
        let ranked = order == .cpu ? groups : groups.sorted {
            if $0.memory != $1.memory { return $0.memory > $1.memory }
            return $0.name < $1.name
        }
        if let bytes = DeveloperGroup.totalResidentSize(of: groups) {
            StatRow(label: "Combined resident size", value: Format.memory(bytes))
        }
        Picker("Rank tools by", selection: $order) {
            Text("Recent CPU").tag(Ranking.cpu)
            Text("Resident memory").tag(Ranking.memory)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)

        ForEach(ranked) { group in
            DisclosureGroup {
                ForEach(group.executables.keys.sorted(), id: \.self) { executable in
                    HStack(alignment: .firstTextBaseline) {
                        Text(executable).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Text("× \(group.executables[executable, default: 0])")
                    }
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }
            } label: {
                groupLabel(group)
            }
        }
        Divider()
        message("100% CPU equals one core, averaged over up to a minute. Summed resident sizes can count shared memory twice.")
        message("Only exact tool names are included. These readings can’t identify a job or its progress.")
    }

    private func groupLabel(_ group: DeveloperGroup) -> some View {
        let cpu = String(format: "%.1f%%", group.cpu)
        let memory = Format.memory(group.memory)
        let count = group.count == 1 ? "1 process" : "\(group.count) processes"
        return HStack(spacing: 5) {
            Text(group.name).fontWeight(.medium)
            Text("×\(group.count)").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(cpu)
                .foregroundStyle(order == .cpu ? Color.primary : .secondary)
            Text(memory)
                .foregroundStyle(order == .memory ? Color.primary : .secondary)
                .frame(minWidth: 68, alignment: .trailing)
        }
        .font(.callout.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name), \(count)")
        .accessibilityValue("Recent CPU \(cpu), resident memory \(memory)")
        .accessibilityHint("Shows the matched executable names")
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
