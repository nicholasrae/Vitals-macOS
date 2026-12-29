import AppKit
import SwiftUI

enum AppIdentity {
    #if MONITORING_ONLY
    static let name = "Vitals Monitor"
    #else
    static let name = "Vitals"
    #endif

    /// Version and optional release stage from the app bundle, or a note for `swift run`.
    static let version = version(from: Bundle.main.infoDictionary)

    static func version(from info: [String: Any]?) -> String {
        guard let number = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        // macOS wants plain numbers in the version, so the beta label has its own key.
        guard let stage = info?["VitalsReleaseStage"] as? String, !stage.isEmpty else { return number }
        return "\(number) \(stage)"
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var island: IslandController?
    private let welcome = WelcomeWindow()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only: no Dock icon, also when launched with `swift run`.
        NSApp.setActivationPolicy(.accessory)
        island = IslandController(monitor: .shared)
        #if !MONITORING_ONLY
        FanController.shared.attach(to: .shared)
        #endif
        if !WelcomeWindow.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent) {
            welcome.show()
        }
    }

    /// Opening the app again is the way back in when macOS has hidden the menu-bar item.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        welcome.show(reopening: true)
        return false
    }

    #if !MONITORING_ONLY
    func applicationWillTerminate(_ notification: Notification) {
        FanController.shared.restoreAutomaticBeforeExit()
    }
    #endif
}

@main
struct VitalsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// The scenes depend only on settings and on which modules the Mac has, never on
    /// live readings; the labels observe the readings themselves. That keeps each
    /// tick from rebuilding every menu-bar item.
    @ObservedObject private var availability = Monitor.shared.availability

    @AppStorage(SettingsKey.showCPU) private var showCPU = true
    @AppStorage(SettingsKey.showMemory) private var showMemory = true
    @AppStorage(SettingsKey.showDisk) private var showDisk = true
    @AppStorage(SettingsKey.showNetwork) private var showNetwork = true
    @AppStorage(SettingsKey.showBattery) private var showBattery = true
    @AppStorage(SettingsKey.showGPU) private var showGPU = true
    @AppStorage(SettingsKey.showSensors) private var showSensors = true
    @AppStorage(SettingsKey.showBluetooth) private var showBluetooth = true
    @AppStorage(SettingsKey.pinnedFirst) private var pinnedFirst = Module.cpu.rawValue
    @AppStorage(SettingsKey.pinnedSecond) private var pinnedSecond = Module.gpu.rawValue
    /// On by default: one item is a calmer first launch than eight.
    @AppStorage(SettingsKey.combined) private var combined = true

    private var layout: MenuBarLayout {
        MenuBarLayout(modules: Module.allCases.filter(isShown),
                      first: pinnedFirst, second: pinnedSecond, combined: combined)
    }

    /// Separate mode: a fixed row of slots, filled in the order chosen in Settings.
    /// Earlier slots stay visible longest when macOS runs out of room and tucks the
    /// rest behind its « button.
    /// Combined mode: one item showing the two chosen readings, with every
    /// included module in its popover.
    var body: some Scene {
        let order = layout.order
        // Read-only bindings: macOS reports an item as removed whenever Vitals hides
        // it, and writing that back would switch the module off. Only Settings
        // changes these preferences.
        MenuBarExtra(isInserted: Binding(get: { layout.usesCombinedItem }, set: { _ in })) {
            CombinedPopover(modules: layout.modules)
                .fitsMenuBarWindow()
                .environmentObject(Monitor.shared)
        } label: {
            CombinedLabel(modules: layout.pins)
        }
        .menuBarExtraStyle(.window)

        slot(order[0])
        slot(order[1])
        slot(order[2])
        slot(order[3])
        slot(order[4])
        slot(order[5])
        slot(order[6])
        slot(order[7])

        Settings {
            SettingsView().environmentObject(Monitor.shared)
        }
        .commands {
            CommandGroup(replacing: .appSettings) { SettingsCommand() }
        }
    }

    private func isShown(_ module: Module) -> Bool {
        isEnabled(module) && availability.contains(module)
    }

    private func slot(_ module: Module) -> some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { !combined && isShown(module) },
            set: { _ in }
        )) {
            ModulePopover(module: module)
                .fitsMenuBarWindow()
                .environmentObject(Monitor.shared)
        } label: {
            ModuleLabel(module: module)
        }
        .menuBarExtraStyle(.window)
    }

    private func isEnabled(_ module: Module) -> Bool {
        switch module {
        case .cpu: showCPU
        case .gpu: showGPU
        case .memory: showMemory
        case .disk: showDisk
        case .network: showNetwork
        case .battery: showBattery
        case .sensors: showSensors
        case .bluetooth: showBluetooth
        }
    }
}

struct ModulePopover: View {
    var module: Module

    var body: some View {
        Group {
            switch module {
            case .cpu: CPUPopover()
            case .gpu: GPUPopover()
            case .memory: MemoryPopover()
            case .disk: DiskPopover()
            case .network: NetworkPopover()
            case .battery: BatteryPopover()
            case .sensors: SensorsPopover()
            case .bluetooth: BluetoothPopover()
            }
        }
        .tracksOpenPopover(.detail(module))
    }
}

/// A module's icon and live reading in the menu bar. Symbols render as templates,
/// so macOS tints them to suit a light or dark menu bar.
struct ModuleLabel: View {
    @ObservedObject private var label: MenuBarLabelState

    init(module: Module) {
        label = Monitor.shared.labels[module]!
    }

    var body: some View {
        if label.stacked != nil {
            // Two lines can't be plain label text, so they are drawn as an image.
            Image(nsImage: MenuBarReading.render([label]))
                .accessibilityLabel(label.spoken)
        } else {
            HStack(spacing: 3) {
                Image(systemName: label.symbol)
                Text(label.text).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label.spoken)
        }
    }
}

/// One reading as drawn into a menu-bar image: its symbol and its text, or two
/// stacked lines in a fixed width.
struct MenuBarReading: View {
    var label: MenuBarLabelState

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: label.symbol)
            if let stacked = label.stacked {
                // Measured: at 9 pt the widest value ("↓1000M") is 39.5 pt wide and
                // the two lines are 19 pt tall, inside the 22 pt menu bar.
                VStack(alignment: .trailing, spacing: -3) {
                    ForEach(stacked, id: \.self) {
                        Text($0).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
            } else {
                Text(label.text).monospacedDigit()
            }
        }
    }

    /// Draws readings into one template image, which macOS tints for a light or dark
    /// menu bar like any symbol.
    @MainActor
    static func render(_ labels: [MenuBarLabelState]) -> NSImage {
        let content = HStack(spacing: 9) {
            ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                MenuBarReading(label: label)
            }
        }
        .font(Font(NSFont.menuBarFont(ofSize: 0)))
        .foregroundStyle(.black)
        .fixedSize()

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

/// The combined item's label: up to two readings side by side.
///
/// A menu-bar label keeps only one image and one piece of text from its view (and
/// drops symbols placed inside text), so both readings are drawn into one template
/// image, which macOS tints for a light or dark menu bar like any symbol. It is
/// redrawn only when a reading's text changes.
struct CombinedLabel: View {
    @ObservedObject private var first: MenuBarLabelState
    @ObservedObject private var second: MenuBarLabelState
    private let count: Int

    init(modules: [Module]) {
        let labels = modules.prefix(2).compactMap { Monitor.shared.labels[$0] }
        count = labels.count
        first = labels.first ?? MenuBarLabelState()
        second = labels.dropFirst().first ?? MenuBarLabelState()
    }

    var body: some View {
        switch count {
        case 0:
            Image(systemName: "waveform.path.ecg")
                .accessibilityLabel(AppIdentity.name)
        case 1:
            Image(nsImage: MenuBarReading.render([first]))
                .accessibilityLabel(first.spoken)
        default:
            Image(nsImage: MenuBarReading.render([first, second]))
                .accessibilityLabel("\(first.spoken); \(second.spoken)")
        }
    }

}
