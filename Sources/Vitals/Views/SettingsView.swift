import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Which Settings tab is showing. Shared, so "Edit Curve…" in the Sensors menu can
/// switch tabs even while Settings is already open.
final class SettingsNavigation: ObservableObject {
    enum Tab: Hashable { case menuBar, island, sensors, general }

    static let shared = SettingsNavigation()
    @Published var tab: Tab = .menuBar
}

/// Settings tabs size to their contents and scroll on smaller displays.
struct SettingsView: View {
    @ObservedObject private var navigation = SettingsNavigation.shared

    var body: some View {
        TabView(selection: $navigation.tab) {
            MenuBarSettings()
                .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
                .tag(SettingsNavigation.Tab.menuBar)
            IslandSettings()
                .tabItem { Label("Island", systemImage: "capsule.tophalf.filled") }
                .tag(SettingsNavigation.Tab.island)
            SensorSettings()
                .tabItem { Label("Sensors", systemImage: "thermometer.medium") }
                .tag(SettingsNavigation.Tab.sensors)
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsNavigation.Tab.general)
        }
        .frame(width: 400)
        .background { FollowsActiveSpace() }
    }
}

/// Lets Settings open over a full-screen app. SwiftUI marks its Settings window as unable
/// to share a full-screen Space, so it would open on the desktop, out of sight. SwiftUI
/// also restores that mark on layout changes, so the window's behavior is observed.
private struct FollowsActiveSpace: NSViewRepresentable {
    final class SpaceView: NSView {
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.collectionBehavior, options: .initial) { window, _ in
                var behavior = window.collectionBehavior
                behavior.subtract([.canJoinAllSpaces, .fullScreenNone, .fullScreenPrimary])
                behavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
                // Setting it notifies again, so stop once nothing changes.
                if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
            }
        }
    }

    func makeNSView(context: Context) -> SpaceView { SpaceView() }
    func updateNSView(_ view: SpaceView, context: Context) {}
}

private extension View {
    /// Each tab sizes the window to its own content.
    func settingsTab() -> some View {
        formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: min(660, max(280, (NSScreen.main?.visibleFrame.height ?? 768) - 120)))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Menu bar

private struct MenuBarSettings: View {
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
    @AppStorage(SettingsKey.combined) private var combined = true
    @AppStorage(SettingsKey.developerView) private var developerView = false

    private var availableModules: [Module] {
        // Disabled Bluetooth is never polled, so its toggle must remain reachable.
        Module.allCases.filter { availability.contains($0) || $0 == .bluetooth }
    }

    /// Modules switched on, which are the only ones the two pickers can offer.
    private var shownModules: [Module] {
        availableModules.filter { availability.contains($0) && isOn($0).wrappedValue }
    }

    var body: some View {
        let layout = MenuBarLayout(modules: shownModules, first: pinnedFirst,
                                   second: pinnedSecond, combined: combined)
        Form {
            Section {
                Picker("Layout", selection: $combined) {
                    Text("Separate items").tag(false)
                    Text("One combined item").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(combined
                     ? "One item shows up to two readings. Open it for an overview and module details."
                     : "Each module gets its own menu-bar item.")
            }

            if combined {
                Section {
                    Toggle("Show Developer View", isOn: $developerView)
                } footer: {
                    Text("Adds a terminal tab to the combined item. Groups recognizable tools by process name only while you view it.")
                }
            }

            if !layout.pins.isEmpty {
                Section {
                    ForEach(Array(layout.pins.enumerated()), id: \.offset) { index, pin in
                        let choice = Binding(get: { pin }, set: { module in
                            let updated = layout.selecting(module, at: index)
                            guard updated.count == 2, updated != layout.pins else { return }
                            pinnedFirst = updated[0].rawValue
                            pinnedSecond = updated[1].rawValue
                        })
                        Picker(index == 0 ? "First" : "Second", selection: choice) {
                            ForEach(layout.modules) { Label($0.title, systemImage: $0.symbol).tag($0) }
                        }
                        .disabled(layout.modules.count == 1)
                    }
                } header: {
                    Text(combined ? "Readings in the Menu Bar" : "Keep Visible")
                } footer: {
                    Text(pinFooter)
                }
            }

            Section(combined ? "Include in Combined Item" : "Show in Menu Bar") {
                if layout.modules.isEmpty {
                    Text("Turn on a module to show a reading in the menu bar.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(availableModules) { module in
                    moduleToggle(module, visibleCount: layout.modules.count)
                }
            }
        }
        .settingsTab()
    }

    private var pinFooter: String {
        let one = shownModules.count < 2
        if combined {
            return one ? "Shown in the combined item." : "Shown side by side in the combined item."
        }
        return "When the menu bar runs out of room, macOS hides items behind «. "
            + (one ? "This one is placed where it stays visible longest."
                   : "These two are placed where they stay visible longest.")
    }

    private func isOn(_ module: Module) -> Binding<Bool> {
        switch module {
        case .cpu: $showCPU
        case .gpu: $showGPU
        case .memory: $showMemory
        case .disk: $showDisk
        case .network: $showNetwork
        case .battery: $showBattery
        case .sensors: $showSensors
        case .bluetooth: $showBluetooth
        }
    }

    /// Keep one reading enabled while the user is choosing modules.
    private func moduleToggle(_ module: Module, visibleCount: Int) -> some View {
        let binding = isOn(module)
        return Toggle(isOn: binding) {
            Label(module.title, systemImage: module.symbol)
        }
        .disabled(binding.wrappedValue && availability.contains(module) && visibleCount <= 1)
    }
}

// MARK: - Dynamic Island

private struct IslandSettings: View {
    @AppStorage(SettingsKey.showIsland) private var showIsland = true
    @AppStorage(SettingsKey.islandReadings) private var islandReadings = false

    var body: some View {
        Form {
            Section {
                Toggle("Expand from the notch", isOn: $showIsland)
            } footer: {
                Text("Point at the notch for an overview. Without a notch, point at the handle at the top centre.")
            }
            Section {
                Toggle("Show CPU and temperature beside the notch", isOn: $islandReadings)
                    .disabled(!showIsland)
            } footer: {
                Text("Covers any menu-bar items next to the notch.")
            }
        }
        .settingsTab()
    }
}

// MARK: - Sensors and fans

private struct SensorSettings: View {
    #if !MONITORING_ONLY
    @EnvironmentObject private var monitor: Monitor
    @ObservedObject private var fanController = FanController.shared
    #endif
    @AppStorage(SettingsKey.useFahrenheit) private var useFahrenheit = false

    var body: some View {
        Form {
            Section {
                Picker("Temperature", selection: $useFahrenheit) {
                    Text("Celsius (°C)").tag(false)
                    Text("Fahrenheit (°F)").tag(true)
                }
            }
            #if MONITORING_ONLY
            Section {
                Label("\(AppIdentity.name) shows fan speeds on supported Macs. It never changes them.", systemImage: "fan")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            #else
            if fanController.isInstalled || fanController.errorMessage != nil
                || monitor.sensors?.fans.contains(where: \.canControl) == true {
                Section {
                    LabeledContent("Fan helper") {
                        if fanController.updateAvailable {
                            InstallFanHelperButton(title: "Update…", controller: fanController)
                        }
                        if fanController.isWorking {
                            ProgressView().controlSize(.small)
                        } else if fanController.isInstalled {
                            Button("Remove…") { fanController.uninstall() }
                        } else {
                            InstallFanHelperButton(title: "Install…", controller: fanController)
                        }
                    }
                    .disabled(!fanController.canManageHelper)
                    if fanController.restoring {
                        Text("Returning fans to macOS…")
                    } else if fanController.restoreFailed || fanController.updateAvailable || fanController.mode != .automatic {
                        LabeledContent("Fan control") {
                            Button(fanController.restoreFailed ? "Retry Automatic" : "Return to Automatic") {
                                fanController.setMode(.automatic)
                            }
                        }
                    }
                    if let error = fanController.errorMessage {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                } footer: {
                    if fanController.updateAvailable {
                        Text("A matching helper is required for manual speeds and curves. Return to Automatic before updating or removing the helper.")
                    } else {
                        Text("Fan control is experimental. Installing the optional helper lets any account on this Mac change fan speeds. Leave fans on Automatic for macOS to manage cooling.")
                    }
                }
                if fanController.isInstalled && !fanController.updateAvailable {
                    FanCurveSection()
                }
            }
            #endif
        }
        .settingsTab()
        #if !MONITORING_ONLY
        .tracksOpenPopover(.sensorSettings)
        #endif
        // Update the menu bar now rather than at the next reading.
        .onChange(of: useFahrenheit) { _, _ in Monitor.shared.refreshLabels() }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage(SettingsKey.refreshInterval) private var refreshInterval = 2.0
    @AppStorage(SettingsKey.hideWelcomeWindow) private var hideWelcomeWindow = false

    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?

    /// Login items only work from a real .app bundle, not `swift run`.
    private var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    var body: some View {
        Form {
            Section {
                Slider(value: $refreshInterval, in: 1...10, step: 1) {
                    Text("Refresh")
                } minimumValueLabel: {
                    Text("1s")
                } maximumValueLabel: {
                    Text("10s")
                }
            } footer: {
                Text(refreshInterval == 1 ? "Every second" : "Every \(Int(refreshInterval)) seconds")
            }
            Section {
                if isBundled, loginStatus == .requiresApproval {
                    LabeledContent("Open at login") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                } else {
                    Toggle("Open at login", isOn: Binding(
                        get: { loginStatus == .enabled },
                        set: setOpenAtLogin
                    ))
                    .disabled(!isBundled)
                }
                if let loginError {
                    Text(loginError).font(.callout).foregroundStyle(.red)
                }
            } footer: {
                if !isBundled {
                    Text("Available when running the bundled \(AppIdentity.name).app.")
                } else if loginStatus == .requiresApproval {
                    Text("To open \(AppIdentity.name) at login, allow it in System Settings.")
                }
            }
            Section {
                Toggle("Show welcome window", isOn: Binding(
                    get: { !hideWelcomeWindow },
                    set: { hideWelcomeWindow = !$0 }
                ))
            } footer: {
                Text("When this is off, opening \(AppIdentity.name) while it’s running takes you straight to Settings.")
            }
            Section {
                LabeledContent("Version", value: AppIdentity.version)
            }
            if let supportURL = URL(string: "https://ko-fi.com/D1D21UUWPE") {
                Section {
                    Link(destination: supportURL) {
                        Label("Buy the creator a coffee", systemImage: "cup.and.saucer")
                    }
                } footer: {
                    Text("Opens Ko-fi in your browser. Tips are optional and every feature is free.")
                }
            }
        }
        .settingsTab()
        .onChange(of: refreshInterval) { _, interval in
            Monitor.shared.start(interval: interval)
        }
        // It can be changed in System Settings → Login Items while Vitals runs.
        .onAppear(perform: refreshLoginStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private func refreshLoginStatus() {
        let status = SMAppService.mainApp.status
        if status != loginStatus { loginError = nil }
        loginStatus = status
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        refreshLoginStatus()
        guard loginStatus != .requiresApproval, enabled != (loginStatus == .enabled) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = "Couldn't change the login item: \(error.localizedDescription)"
        }
        refreshLoginStatus()
    }
}
