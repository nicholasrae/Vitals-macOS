#if !MONITORING_ONLY
import SwiftUI

/// Fan-curve settings: which temperature to follow, where fans start rising,
/// and where they reach full speed, with a live preview.
struct FanCurveSection: View {
    @ObservedObject private var controller = FanController.shared
    @EnvironmentObject private var monitor: Monitor

    @AppStorage(SettingsKey.fanCurveSource) private var source = FanController.CurveSource.cpu.rawValue
    @AppStorage(SettingsKey.fanCurveStart) private var start = 55.0
    @AppStorage(SettingsKey.fanCurveFull) private var full = 85.0
    @AppStorage(SettingsKey.useFahrenheit) private var useFahrenheit = false

    var body: some View {
        Section {
            Picker("Follow", selection: $source) {
                ForEach(FanController.CurveSource.allCases) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("Start rising at") {
                HStack {
                    Slider(value: $start, in: FanController.curveRange.lowerBound...(FanController.maximumFullSpeed - FanController.minimumSpan), step: 1)
                        .accessibilityLabel("Start rising at")
                        .accessibilityValue(Format.temperatureWithUnit(start))
                    Text(Format.temperatureWithUnit(start)).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
            }
            LabeledContent("Full speed at") {
                HStack {
                    Slider(value: $full, in: (FanController.curveRange.lowerBound + FanController.minimumSpan)...FanController.maximumFullSpeed, step: 1)
                        .accessibilityLabel("Full speed at")
                        .accessibilityValue(Format.temperatureWithUnit(full))
                    Text(Format.temperatureWithUnit(full)).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
            }
            FanCurveChart(start: start, full: full, current: liveTemperature,
                          usesFahrenheit: useFahrenheit)
                .frame(height: 84)
        } header: {
            Text("Fan Curve")
        } footer: {
            Text("In Curve mode, fans rise from minimum to maximum speed between these temperatures. If readings stop, Vitals requests automatic control.")
        }
        // Keep at least a few degrees between the two points.
        .onChange(of: start) { _, value in
            if full < value + FanController.minimumSpan { full = value + FanController.minimumSpan }
            controller.curveSettingsChanged()
        }
        .onChange(of: full) { _, value in
            if start > value - FanController.minimumSpan { start = value - FanController.minimumSpan }
            controller.curveSettingsChanged()
        }
        .onChange(of: source) { _, _ in controller.curveSettingsChanged() }
    }

    private var liveTemperature: Double? {
        guard !monitor.isStale(.sensors), let sensors = monitor.sensors else { return nil }
        return (FanController.CurveSource(rawValue: source) ?? .cpu).temperature(in: sensors)
    }
}

/// Fan speed (minimum to maximum) against temperature, with the current reading marked.
/// The temperature scale sits below the plot so nothing overlaps the curve.
struct FanCurveChart: View {
    var start: Double
    var full: Double
    var current: Double?
    /// Part of the view's identity, so the labels redraw when the unit changes.
    var usesFahrenheit: Bool

    private let range = FanController.curveRange
    private let axisHeight: CGFloat = 14

    private func xPosition(_ celsius: Double, width: CGFloat) -> CGFloat {
        CGFloat((min(range.upperBound, max(range.lowerBound, celsius)) - range.lowerBound)
                / (range.upperBound - range.lowerBound)) * width
    }

    var body: some View {
        VStack(spacing: 2) {
            plot
            axis.frame(height: axisHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fan curve")
        .accessibilityValue("Minimum speed up to \(Format.temperatureWithUnit(start)), full speed from \(Format.temperatureWithUnit(full))"
                            + (current.map { ", now \(Format.temperatureWithUnit($0))" } ?? ""))
    }

    private var plot: some View {
        Canvas { context, size in
            let inset: CGFloat = 6
            let x = { (celsius: Double) in xPosition(celsius, width: size.width) }
            let y = { (fraction: Double) in size.height - inset - CGFloat(fraction) * (size.height - inset * 2) }

            context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6),
                         with: .style(.quaternary.opacity(0.5)))

            var line = Path()
            line.addLines([CGPoint(x: 0, y: y(0)), CGPoint(x: x(start), y: y(0)),
                           CGPoint(x: x(full), y: y(1)), CGPoint(x: size.width, y: y(1))])
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.3), .cyan.opacity(0.03)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(.cyan),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            guard let current else { return }
            let fraction = FanController.curveFraction(at: current, start: start, full: full)
            let marker = CGPoint(x: x(current), y: y(fraction))
            var guide = Path()
            guide.move(to: CGPoint(x: marker.x, y: 0))
            guide.addLine(to: CGPoint(x: marker.x, y: size.height))
            context.stroke(guide, with: .color(.secondary.opacity(0.6)),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            context.fill(Path(ellipseIn: CGRect(x: marker.x - 4, y: marker.y - 4, width: 8, height: 8)),
                         with: .color(.primary))

            // Beside the guide, on whichever side has room, and at the top unless the
            // marker is up there, in which case at the bottom, clear of the curve.
            let label = context.resolve(Text("Now \(Format.temperatureWithUnit(current))")
                .font(.caption2.weight(.medium)).foregroundStyle(.secondary))
            let labelSize = label.measure(in: size)
            let onRight = marker.x + 6 + labelSize.width <= size.width
            let atTop = marker.y > labelSize.height + 8
            context.draw(label,
                         at: CGPoint(x: onRight ? marker.x + 6 : marker.x - 6, y: atTop ? 3 : size.height - 3),
                         anchor: atTop ? (onRight ? .topLeading : .topTrailing)
                                       : (onRight ? .bottomLeading : .bottomTrailing))
        }
    }

    /// The temperature scale, with the two curve points marked.
    private var axis: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                // The scale's ends, unless a curve point's label would sit on them.
                if xPosition(start, width: width) > 50 {
                    Text(Format.temperature(range.lowerBound))
                        .position(x: 10, y: 7)
                }
                if xPosition(full, width: width) < width - 54 {
                    Text(Format.temperature(range.upperBound))
                        .position(x: width - 10, y: 7)
                }
                Text(Format.temperature(start)).foregroundStyle(.cyan)
                    .position(x: min(width - 34, max(30, xPosition(start, width: width))), y: 7)
                Text(Format.temperature(full)).foregroundStyle(.cyan)
                    .position(x: min(width - 34, max(30, xPosition(full, width: width))), y: 7)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
        }
    }
}
#endif
