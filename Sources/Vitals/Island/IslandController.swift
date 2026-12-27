import AppKit
import Combine
import SwiftUI

/// Geometry and hover state shared between the island's panel and its SwiftUI content.
final class IslandState: ObservableObject {
    static let wingWidth: CGFloat = 64

    @Published var expanded = false
    @Published var notchWidth: CGFloat = 0
    @Published var notchHeight: CGFloat = 32
    /// Show readings beside the notch while collapsed. Off by default because
    /// they sit on top of whatever menu-bar items are next to the notch.
    @Published var showsReadings = false

    var collapsedSize: CGSize {
        if showsReadings {
            return CGSize(width: notchWidth + Self.wingWidth * 2, height: notchHeight)
        }
        // Exactly the notch, so nothing in the menu bar is covered. Without a
        // notch, a slim handle at the top edge marks where to point.
        return notchWidth > 0 ? CGSize(width: notchWidth, height: notchHeight)
                              : CGSize(width: 72, height: 5)
    }

    var expandedSize: CGSize {
        // The overview measures 114 pt below the notch row; a little slack on top.
        CGSize(width: max(collapsedSize.width + 40, 500), height: notchHeight + 116)
    }
}

/// A black panel that hugs the display notch (or the top centre of a notchless display),
/// shows two live readings beside it, and expands into an overview on hover.
final class IslandController {
    private let monitor: Monitor
    private let state = IslandState()
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []

    init(monitor: Monitor) {
        self.monitor = monitor
        monitor.island = state
        let center = NotificationCenter.default
        // Every preference write posts this, so only act when the island's own settings change.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let settings = (Self.isEnabled, UserDefaults.standard.bool(forKey: SettingsKey.islandReadings))
            if let last = self.lastSettings, last == settings { return }
            self.refresh()
        })
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        refresh()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKey.showIsland) as? Bool ?? true
    }

    private var lastSettings: (Bool, Bool)?

    private func refresh() {
        // The new geometry supersedes the old animation and its pointer tracking.
        pendingHover?.cancel()
        pendingHover = nil
        cancelCollapse()
        lastSettings = (Self.isEnabled, UserDefaults.standard.bool(forKey: SettingsKey.islandReadings))
        guard Self.isEnabled, let screen = targetScreen else {
            // Start from a clean, collapsed state if it's switched back on later.
            state.expanded = false
            state.showsReadings = false
            panel?.orderOut(nil)
            return
        }
        measure(screen)
        state.showsReadings = UserDefaults.standard.bool(forKey: SettingsKey.islandReadings)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(frame(for: state.expanded ? state.expandedSize : state.collapsedSize, on: screen),
                       display: true)
        panel.orderFrontRegardless()
        let inside = panel.frame.contains(NSEvent.mouseLocation)
        if state.expanded != inside { hover(inside) }
    }

    /// The display with a notch if there is one, otherwise the main display.
    private var targetScreen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func measure(_ screen: NSScreen) {
        let inset = screen.safeAreaInsets.top
        if inset > 0 {
            let left = screen.auxiliaryTopLeftArea?.width ?? 0
            let right = screen.auxiliaryTopRightArea?.width ?? 0
            state.notchWidth = max(0, screen.frame.width - left - right)
            state.notchHeight = inset
        } else {
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            state.notchWidth = 0
            state.notchHeight = menuBar > 0 ? menuBar : 24
        }
    }

    private func frame(for size: CGSize, on screen: NSScreen) -> NSRect {
        NSRect(x: (screen.frame.midX - size.width / 2).rounded(),
               y: screen.frame.maxY - size.height,
               width: size.width, height: size.height)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        // Not `.fullScreenAuxiliary`: the island stays out of full-screen apps and video.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let host = IslandHostingView(rootView: IslandView(state: state, monitor: monitor))
        host.onHover = { [weak self] inside in self?.hover(inside) }
        panel.contentView = host
        return panel
    }

    private var pendingHover: DispatchWorkItem?
    private var pendingCollapse: DispatchWorkItem?

    private func cancelCollapse() {
        pendingCollapse?.cancel()
        pendingCollapse = nil
        panel?.ignoresMouseEvents = false
    }

    /// Waits a moment before reacting, so sweeping the pointer across the top of the
    /// screen doesn't flash the island open, and a brief slip outside doesn't close it.
    private func hover(_ inside: Bool) {
        pendingHover?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setExpanded(inside) }
        pendingHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.15 : 0.25), execute: work)
    }

    private func setExpanded(_ expanded: Bool) {
        guard let panel, let screen = panel.screen ?? targetScreen, state.expanded != expanded else { return }
        if expanded {
            cancelCollapse()
            // Grow the window first so the content has room to animate into.
            panel.setFrame(frame(for: state.expandedSize, on: screen), display: true)
            state.expanded = true
        } else {
            state.expanded = false
            // Let clicks through at once, then shrink once the collapse animation has
            // finished, so the emptying window never swallows clicks or re-opens.
            panel.ignoresMouseEvents = true
            let work = DispatchWorkItem { [weak self] in
                guard let self, let panel = self.panel else { return }
                self.pendingCollapse = nil
                if let current = panel.screen ?? self.targetScreen {
                    panel.setFrame(self.frame(for: self.state.collapsedSize, on: current), display: true)
                }
                panel.ignoresMouseEvents = false
                // The pointer may have come back to the notch while clicks passed
                // through; no "entered" event arrives for that, so check directly.
                if panel.isVisible, panel.frame.contains(NSEvent.mouseLocation) {
                    self.hover(true)
                }
            }
            pendingCollapse = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }
}

/// Tracks the pointer even while Vitals is not the active app, which SwiftUI's
/// `onHover` does not do reliably for a background panel.
private final class IslandHostingView: NSHostingView<IslandView> {
    var onHover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}
