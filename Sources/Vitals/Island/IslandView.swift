import SwiftUI

/// The island's shape. It watches only the island's own state; the parts that show
/// readings watch the monitor themselves, so a collapsed island that shows nothing
/// isn't redrawn on every tick.
struct IslandView: View {
    @ObservedObject var state: IslandState
    var monitor: Monitor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = state.expanded ? state.expandedSize : state.collapsedSize
        let radius = state.expanded ? 24 : min(10, size.height)
        // Expanded, the top corners flare out into the screen edge like the hardware
        // notch does; collapsed they're square, so it matches the notch exactly.
        let shoulder: CGFloat = state.expanded ? 10 : 0
        let shape = IslandShape(shoulder: shoulder, bottomRadius: radius)
        ZStack(alignment: .top) {
            // Without a notch the collapsed handle is translucent, so it reads as a
            // marker rather than a stray black bar on a light menu bar.
            shape
                .fill(.black.opacity(state.expanded || state.notchWidth > 0 || state.showsReadings ? 1 : 0.35))
            // A faint edge, only while expanded, so it holds its shape on dark wallpaper.
            // strokeBorder keeps the whole line inside the window; a plain stroke would
            // lose its outer half at the panel's edge.
            shape
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.03), .white.opacity(0.14)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .opacity(state.expanded ? 1 : 0)

            VStack(spacing: 0) {
                if state.expanded || state.showsReadings {
                    IslandWings(monitor: monitor, notchWidth: state.notchWidth)
                        .frame(height: state.notchHeight)
                        // The expanded overview already announces both readings.
                        .accessibilityHidden(state.expanded)
                        .transition(.opacity)
                }
                if state.expanded {
                    IslandOverview(monitor: monitor)
                        .transition(reduceMotion ? .opacity
                                                 : .opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                }
            }
            .padding(.horizontal, shoulder)
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.8),
                   value: state.expanded)
        .environment(\.colorScheme, .dark)
    }
}

/// A rectangle hanging from the top edge, with rounded bottom corners and, when
/// `shoulder` is above zero, concave top corners that curve out into the edge.
struct IslandShape: InsettableShape {
    var shoulder: CGFloat
    var bottomRadius: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> IslandShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shoulder, bottomRadius) }
        set { shoulder = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let s = max(0, min(shoulder, rect.width / 4, rect.height / 2))
        let b = max(0, min(bottomRadius, (rect.width - 2 * s) / 2, rect.height - s))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        if s > 0 {
            path.addArc(tangent1End: CGPoint(x: rect.minX + s, y: rect.minY),
                        tangent2End: CGPoint(x: rect.minX + s, y: rect.maxY), radius: s)
        }
        path.addArc(tangent1End: CGPoint(x: rect.minX + s, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX - s, y: rect.maxY), radius: b)
        path.addArc(tangent1End: CGPoint(x: rect.maxX - s, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX - s, y: rect.minY), radius: b)
        if s > 0 {
            path.addArc(tangent1End: CGPoint(x: rect.maxX - s, y: rect.minY),
                        tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: s)
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// Wings and gauges share a compact reading and a full description for VoiceOver.
struct IslandReading {
    let text: String
    let spoken: String

    init(_ module: Module, monitor: Monitor) {
        self.init(module, value: module.reading(monitor), temperature: monitor.sensors?.headlineTemperature,
                  isStale: module.isStale(monitor))
    }

    init(_ module: Module, value: String, temperature: Double? = nil, isStale: Bool = false) {
        text = isStale ? "—" : value
        let title = module == .sensors ? "Temperature" : module.title
        if isStale {
            spoken = "\(title), out of date"
        } else if let temperature, module == .sensors, value != "—" {
            spoken = "\(title), \(Format.temperatureWithUnit(temperature))"
        } else {
            spoken = "\(title), \(value == "—" ? "no reading" : value)"
        }
    }
}

/// CPU and temperature either side of the notch.
private struct IslandWings: View {
    @ObservedObject var monitor: Monitor
    var notchWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            wing(.cpu)
            Spacer(minLength: notchWidth)
            wing(monitor.sensors?.headlineTemperature == nil ? .memory : .sensors)
        }
    }

    private func wing(_ module: Module) -> some View {
        let reading = IslandReading(module, monitor: monitor)
        return HStack(spacing: 3) {
            Image(systemName: module.symbol).font(.system(size: 10, weight: .semibold))
            Text(reading.text).font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(.white.opacity(0.9))
        .frame(width: IslandState.wingWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.spoken)
    }
}

/// Ring gauges for every module, then network and fan speeds.
private struct IslandOverview: View {
    @ObservedObject var monitor: Monitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if FastSampling.modules.allSatisfy({ monitor.isStale($0) }) {
            Label("Readings are out of date", systemImage: "clock.badge.exclamationmark")
                .font(.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            readings
        }
    }

    private var readings: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                gauge("CPU", .cpu, monitor.cpu.hasUsage ? monitor.cpu.total : 0)
                if !monitor.gpu.gpus.isEmpty {
                    gauge("GPU", .gpu, monitor.gpu.utilization)
                }
                gauge("MEM", .memory, monitor.memory.hasUsage ? monitor.memory.usedFraction : 0)
                if !monitor.volumesAreStale, let disk = monitor.disk.root {
                    gauge("DISK", .disk, disk.usedFraction)
                }
                if let battery = monitor.battery {
                    gauge("BAT", .battery, battery.level)
                }
                if let temperature = monitor.sensors?.headlineTemperature {
                    gauge("TEMP", .sensors, min(1, temperature / 110))
                }
            }
            HStack(spacing: 14) {
                if monitor.network.hasRates && !monitor.isStale(.network) {
                    Label(Format.rate(monitor.network.downRate), systemImage: "arrow.down")
                        .foregroundStyle(ModuleTint.network)
                        .accessibilityLabel("Download \(Format.rate(monitor.network.downRate))")
                    Label(Format.rate(monitor.network.upRate), systemImage: "arrow.up")
                        .foregroundStyle(ModuleTint.upload)
                        .accessibilityLabel("Upload \(Format.rate(monitor.network.upRate))")
                } else {
                    Label(monitor.isStale(.network) ? "Network out of date" : "Network —", systemImage: "network")
                        .foregroundStyle(.secondary)
                }
                if !monitor.isStale(.sensors), let fan = monitor.sensors?.fans.map(\.rpm).max() {
                    Label(fan < 1 ? "Fans off" : String(Int(fan.rounded())) + " rpm", systemImage: "fan")
                        .foregroundStyle(.cyan)
                        .accessibilityLabel(fan < 1 ? "Fans off" : "Fastest fan, \(Int(fan.rounded())) rpm")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private func gauge(_ title: String, _ module: Module, _ fraction: Double) -> some View {
        let reading = IslandReading(module, monitor: monitor)
        let fraction = module.isStale(monitor) ? 0 : fraction
        return VStack(spacing: 5) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: min(1, max(0.001, fraction)))
                    .stroke(module.tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: fraction)
                Text(reading.text)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: 50, height: 50)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.spoken)
    }
}
