import AppKit
import SwiftUI

// MARK: - Liquid Glass
//
// Per Apple's guidance, Liquid Glass is for the controls and navigation layer, not for
// content. Popover content sits on plain cards; only the tab bar and buttons are glass.

/// Liquid Glass on macOS 26+, a translucent material on older systems or toolchains.
struct GlassBackground<S: Shape>: ViewModifier {
    var shape: S

    func body(content: Content) -> some View {
        #if compiler(>=6.2) && !VITALS_NO_GLASS
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content.background(.regularMaterial, in: shape)
    }
}

struct GlassButton: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2) && !VITALS_NO_GLASS
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
        #else
        content.buttonStyle(.bordered)
        #endif
    }
}

/// Groups neighbouring glass controls so macOS 26 draws them as one family, sharing
/// refraction and blending as they move. Plain grouping on older systems.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        #if compiler(>=6.2) && !VITALS_NO_GLASS
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    func glassBackground<S: Shape>(in shape: S) -> some View {
        modifier(GlassBackground(shape: shape))
    }

    func glassButton() -> some View {
        modifier(GlassButton())
    }
}

// MARK: - Building blocks

/// A group of related readings on a quiet, content-layer background.
struct Card<Content: View>: View {
    var title: String?
    var detail: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let detail {
                        Spacer(minLength: 4)
                        Text(detail).font(.caption).monospacedDigit()
                    }
                }
                .foregroundStyle(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.primary.opacity(0.05))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.primary.opacity(0.06))
                }
        }
    }
}

struct StatRow: View {
    var label: String
    var value: String
    var color: Color?
    /// Secondary text shown just before the value, such as a peak reading.
    var detail: String?

    var body: some View {
        HStack(spacing: 6) {
            if let color {
                Circle().fill(color).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let detail {
                Text(detail).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
            }
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct UsageBar: View {
    var label: String
    var fraction: Double
    var color: Color

    var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .style(.quaternary))
            guard fraction > 0 else { return }
            let width = max(size.height, size.width * min(1, fraction))
            let bar = Path(roundedRect: CGRect(x: 0, y: 0, width: width, height: size.height),
                           cornerRadius: size.height / 2)
            context.fill(bar, with: .color(color))
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Format.percent(fraction))
    }
}

/// A filled line chart of recent values. `ceiling` fixes the top of the scale
/// (1 for percentages); nil scales to the largest visible value.
/// Drawn with Canvas: one draw pass per update instead of a view per shape.
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var ceiling: Double?
    var filled = true

    var body: some View {
        Canvas { context, size in
            let points = self.points(in: size)
            guard let first = points.first, let last = points.last, points.count > 1 else { return }
            var line = Path()
            line.addLines(points)
            if filled {
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.35), color.opacity(0.02)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        // The same numbers are always written out beside the chart.
        .accessibilityHidden(true)
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let top = max(ceiling ?? (values.max() ?? 0), .leastNonzeroMagnitude)
        let slots = Monitor.historyLength - 1
        let step = size.width / CGFloat(slots)
        let offset = CGFloat(Monitor.historyLength - values.count) * step
        return values.enumerated().map { index, value in
            let fraction = min(1, max(0, value / top))
            return CGPoint(x: offset + CGFloat(index) * step,
                           y: size.height - 1 - CGFloat(fraction) * (size.height - 2))
        }
    }
}

/// One bar per CPU core.
struct CoreBars: View {
    var loads: [Double]
    var color: Color

    var body: some View {
        Canvas { context, size in
            guard !loads.isEmpty else { return }
            let gap: CGFloat = loads.count > 16 ? 2 : 3
            let width = (size.width - gap * CGFloat(loads.count - 1)) / CGFloat(loads.count)
            for (index, load) in loads.enumerated() {
                let x = CGFloat(index) * (width + gap)
                context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: width, height: size.height),
                                  cornerRadius: 2),
                             with: .style(.quaternary))
                let height = max(2, size.height * min(1, max(0, load)))
                context.fill(Path(roundedRect: CGRect(x: x, y: size.height - height, width: width, height: height),
                                  cornerRadius: 2),
                             with: .color(color))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Per-core load")
        .accessibilityValue("Busiest core \(Format.percent(loads.max() ?? 0))")
    }
}

struct ProcessList: View {
    var entries: [ProcessEntry]?
    var value: (ProcessEntry) -> String

    var body: some View {
        if entries == nil {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading…").foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if let entries, !entries.isEmpty {
            VStack(spacing: 5) {
                ForEach(entries) { entry in
                    HStack {
                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(value(entry)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            Text("Process list unavailable").font(.callout).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Popover frame

private struct PopoverScreenHeight: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private extension EnvironmentValues {
    var popoverScreenHeight: CGFloat? {
        get { self[PopoverScreenHeight.self] }
        set { self[PopoverScreenHeight.self] = newValue }
    }
}

struct PopoverScaffold<Content: View>: View {
    var title: String
    var symbol: String
    var headline: String
    var tint: Color
    /// Off where something above already names the view, like the combined tab bar.
    var showsHeader = true
    var stale = false
    @ViewBuilder var content: Content

    @Environment(\.openSettings) private var openSettings
    @Environment(\.popoverScreenHeight) private var screenHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeader { header }
            ViewThatFits(in: .vertical) {
                readings.fixedSize(horizontal: false, vertical: true)
                ScrollView { readings }
                    .frame(height: readingHeight)
            }
            .frame(maxHeight: readingHeight)
            footer
        }
        .padding(12)
        .frame(width: 336)
    }

    // Leave room for the combined tab bar, header, actions and window margins.
    private var readingHeight: CGFloat {
        min(600, max(160, (screenHeight ?? NSScreen.main?.visibleFrame.height ?? 768) - 160))
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 8) {
            if stale {
                Label("Readings are out of date", systemImage: "clock.badge.exclamationmark")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Spacer()
            Text(stale ? "—" : headline)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        GlassGroup {
            HStack(spacing: 8) {
                Button {
                    NSApp.activate()
                    openSettings()
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                }
                .keyboardShortcut(",")
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                } label: {
                    Label("Activity Monitor", systemImage: "waveform.path.ecg")
                        .labelStyle(.iconOnly)
                }
                .help("Open Activity Monitor")
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit \(AppIdentity.name)", systemImage: "power")
                        .labelStyle(.iconOnly)
                }
                .keyboardShortcut("q")
                .help("Quit \(AppIdentity.name)")
            }
            .controlSize(.small)
            .glassButton()
        }
        .padding(.top, 2)
    }
}

// MARK: - Window fitting

/// Menu-bar windows grow to fit taller content but never shrink back, so after a tall
/// tab the popover would hang below the menu bar with an empty gap above it. This
/// keeps the window exactly as tall as its content, top edge pinned under the menu bar.
struct FitsMenuBarWindow: ViewModifier {
    @State private var anchor = WindowAnchor()
    @State private var screenHeight: CGFloat?

    func body(content: Content) -> some View {
        content
            .environment(\.popoverScreenHeight, screenHeight)
            // Measure the tab's own height, including the scroll limit. Otherwise
            // a shorter tab can expand to fill the previous tab's window.
            .fixedSize(horizontal: false, vertical: true)
            .background { WindowAnchorView(anchor: anchor) }
            .onAppear { screenHeight = anchor.view?.window?.screen?.visibleFrame.height }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
                guard let window = anchor.view?.window, (note.object as? NSWindow) === window else { return }
                screenHeight = window.screen?.visibleFrame.height
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { anchor.fit(height: proxy.size.height) }
                        .onChange(of: proxy.size.height) { _, height in anchor.fit(height: height) }
                }
            }
    }
}

extension View {
    func fitsMenuBarWindow() -> some View {
        modifier(FitsMenuBarWindow())
    }

    /// Tell the monitor which detail pages are visible, including tab changes.
    func tracksOpenPopover(_ page: Monitor.Page) -> some View {
        background { PopoverVisibilityView(page: page) }
    }
}

private final class WindowAnchor {
    weak var view: NSView?

    func fit(height: CGFloat) {
        // After SwiftUI's own layout pass, which may have just resized the window.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.view?.window, height > 0 else { return }
            let current = window.frame
            let content = window.contentRect(forFrameRect: current)
            let wanted = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.minY,
                                                                 width: content.width, height: height.rounded(.up)))
            guard abs(wanted.height - current.height) > 0.5 else { return }
            window.setFrame(NSRect(x: current.minX, y: current.maxY - wanted.height,
                                   width: current.width, height: wanted.height),
                            display: true)
        }
    }
}

private struct PopoverVisibilityView: NSViewRepresentable {
    var page: Monitor.Page
    @EnvironmentObject private var monitor: Monitor

    func makeNSView(context: Context) -> VisibilityTrackingView {
        let view = VisibilityTrackingView()
        view.monitor = monitor
        return view
    }

    func updateNSView(_ view: VisibilityTrackingView, context: Context) {
        guard view.popover.page != page else { return }
        view.popover.page = page
        if view.window?.isVisible == true { monitor.popoverChanged(view.popover) }
    }

    final class VisibilityTrackingView: NSView {
        weak var monitor: Monitor?
        let popover = Monitor.Popover()
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            popover.window = window
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
                ) { [weak self] _ in
                    guard let self else { return }
                    self.monitor?.popoverChanged(self.popover)
                }
            }
            monitor?.popoverChanged(popover)
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

private struct WindowAnchorView: NSViewRepresentable {
    let anchor: WindowAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}
