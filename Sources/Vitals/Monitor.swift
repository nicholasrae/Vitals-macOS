import AppKit
import Combine
import Foundation

enum SettingsKey {
    static let showCPU = "showCPU"
    static let showMemory = "showMemory"
    static let showDisk = "showDisk"
    static let showNetwork = "showNetwork"
    static let showBattery = "showBattery"
    static let showGPU = "showGPU"
    static let showSensors = "showSensors"
    static let showBluetooth = "showBluetooth"
    static let pinnedFirst = "pinnedFirst"
    static let pinnedSecond = "pinnedSecond"
    static let combined = "combinedMenuBarItem"
    #if !MONITORING_ONLY
    static let fanMode = "fanMode"
    static let fanCurveSource = "fanCurveSource"
    static let fanCurveStart = "fanCurveStart"
    static let fanCurveFull = "fanCurveFull"
    #endif
    static let showIsland = "showIsland"
    static let islandReadings = "islandReadings"
    static let useFahrenheit = "useFahrenheit"
    static let refreshInterval = "refreshInterval"
    static let hasShownWelcome = "hasShownWelcome"
}

/// Which modules this Mac has the hardware for. It changes rarely, so the menu-bar
/// scenes and Settings watch this instead of every reading.
final class ModuleAvailability: ObservableObject {
    @Published fileprivate(set) var modules: Set<Module> = [.cpu, .memory, .disk, .network]

    func contains(_ module: Module) -> Bool { modules.contains(module) }
}

/// macOS redraws the item on every menu bar, so publish only when its symbol or text changes.
final class MenuBarLabelState: ObservableObject {
    @Published private(set) var symbol = "circle"
    @Published private(set) var text = ""
    private(set) var spoken = ""
    /// Two short lines drawn one above the other instead of `text` (network's down
    /// and up rates), so the item keeps one width however the numbers change.
    private(set) var stacked: [String]?

    fileprivate func update(symbol: String, text: String, spoken: String, stacked: [String]? = nil) {
        self.spoken = spoken
        self.stacked = stacked
        if symbol != self.symbol { self.symbol = symbol }
        if text != self.text { self.text = text }
    }
}

/// Samples every module on a timer and publishes the latest values plus short histories.
///
/// Each sampling tick publishes the fast readings together. Process, volume
/// and Bluetooth results arrive independently on their own schedules.
final class Monitor: ObservableObject {
    static let shared = Monitor()
    static let historyLength = 60

    private(set) var cpu = CPUSample()
    private(set) var memory = MemorySample()
    private(set) var disk = DiskSample()
    private(set) var network = NetworkSample()
    private(set) var battery: BatterySample?
    private(set) var processes: ProcessSample?
    private(set) var didReadVolumes = false
    private(set) var gpu = GPUSample()
    /// Nil when the Mac's sensor controller can't be read.
    private(set) var sensors: SensorSample?
    /// Nil when the Mac has no readable Bluetooth report.
    private(set) var bluetooth: BluetoothSample?

    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var downHistory: [Double] = []
    private(set) var upHistory: [Double] = []
    private(set) var readHistory: [Double] = []
    private(set) var writeHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var temperatureHistory: [Double] = []

    let availability = ModuleAvailability()
    /// One per module, for the menu-bar labels.
    let labels: [Module: MenuBarLabelState] = Dictionary(
        uniqueKeysWithValues: Module.allCases.map { ($0, MenuBarLabelState()) })
    #if !MONITORING_ONLY
    /// Each new sensor reading, for the fan curve.
    let sensorUpdates = PassthroughSubject<(sample: SensorSample?, started: DispatchTime), Never>()
    #endif

    private let cpuReader = CPUReader()
    private let memoryReader = MemoryReader()
    private let diskReader = DiskReader()
    private let networkReader = NetworkReader()
    private let batteryReader = BatteryReader()
    private let processReader = ProcessReader()
    private let gpuReader = GPUReader()
    private let bluetoothReader = BluetoothReader()
    /// Created on the sampling queue: discovering sensor keys takes about half a second.
    private lazy var sensorReader = SensorReader()

    /// Fast reads (system calls, I/O registry, SMC), including the sensors that drive
    /// the fan curve.
    private let queue = DispatchQueue(label: "vitals.sampling", qos: .utility)
    // These three operations can block independently. Only one of each can be
    // in flight, even when the user changes tabs faster than reads complete.
    private let processQueue = DispatchQueue(label: "vitals.processes", qos: .utility)
    private let bluetoothQueue = DispatchQueue(label: "vitals.bluetooth", qos: .utility)
    private let volumeQueue = DispatchQueue(label: "vitals.volumes", qos: .utility)
    private var timer: Timer?
    private var lastVolumesRead = -TimeInterval.infinity
    private var lastBluetoothRead = -TimeInterval.infinity
    private var isSampling = false
    private var isReadingProcesses = false
    private var isReadingBluetooth = false
    private var isReadingVolumes = false

    // A view owns its registration. Windows can be kept alive even after
    // switching from a module back to Overview, so don't retain the view.
    final class Popover: NSObject {
        weak var window: NSWindow?
        var module: Module?
    }
    private let popovers = NSHashTable<Popover>.weakObjects()
    private var visibleModules: Set<Module> {
        Set(popovers.allObjects.compactMap { $0.window?.isVisible == true ? $0.module : nil })
    }

    init() {
        let stored = UserDefaults.standard.double(forKey: SettingsKey.refreshInterval)
        battery = batteryReader.read()
        gpu = gpuReader.read()
        updateAvailability()
        refreshLabels()
        start(interval: stored > 0 ? stored : 2)
    }

    func start(interval: TimeInterval) {
        timer?.invalidate()
        let interval = min(10, max(1, interval))
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.sample()
        }
        // A little slack lets macOS group wake-ups with other work, which saves energy.
        timer.tolerance = interval * 0.1
        // Common modes keep the timer firing while a menu or popover is tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }

    func popoverChanged(_ popover: Popover) {
        popovers.add(popover)
        // Opening a tab should fill in details immediately without injecting
        // an extra, potentially very short interval into every rate chart.
        refreshDetails()
    }

    private func sample() {
        refreshDetails()
        guard !isSampling else { return }
        isSampling = true

        queue.async { [weak self] in
            guard let self else { return }
            let cpu = self.cpuReader.read()
            let memory = self.memoryReader.read()
            let disk = self.diskReader.read()
            let network = self.networkReader.read()
            let battery = self.batteryReader.read()
            let gpu = self.gpuReader.read()
            #if !MONITORING_ONLY
            let sensorStart = DispatchTime.now()
            #endif
            let sensors = self.sensorReader?.read()

            DispatchQueue.main.async {
                self.objectWillChange.send()
                self.cpu = cpu
                self.memory = memory
                self.disk.readRate = disk.readRate
                self.disk.writeRate = disk.writeRate
                self.network = network
                self.battery = battery
                self.gpu = gpu
                self.sensors = sensors.flatMap { $0.isEmpty ? nil : $0 }

                if cpu.hasUsage { Self.push(cpu.total, to: &self.cpuHistory) }
                Self.push(memory.usedFraction, to: &self.memoryHistory)
                Self.push(network.downRate, to: &self.downHistory)
                Self.push(network.upRate, to: &self.upHistory)
                Self.push(disk.readRate, to: &self.readHistory)
                Self.push(disk.writeRate, to: &self.writeHistory)
                if !gpu.gpus.isEmpty { Self.push(gpu.utilization, to: &self.gpuHistory) }
                if let temperature = self.sensors?.headlineTemperature {
                    Self.push(temperature, to: &self.temperatureHistory)
                }

                self.updateAvailability()
                self.refreshLabels()
                #if !MONITORING_ONLY
                self.sensorUpdates.send((self.sensors, sensorStart))
                #endif
                self.isSampling = false
            }
        }
    }

    private func refreshDetails() {
        let now = ProcessInfo.processInfo.systemUptime
        let modules = visibleModules
        if modules.contains(.cpu) || modules.contains(.memory) {
            if !isReadingProcesses {
                isReadingProcesses = true
                processQueue.async { [weak self] in
                    guard let self else { return }
                    let sample = self.processReader.read()
                    DispatchQueue.main.async {
                        self.isReadingProcesses = false
                        guard !self.visibleModules.isDisjoint(with: [.cpu, .memory]) else { return }
                        self.objectWillChange.send()
                        self.processes = sample
                    }
                }
            }
        } else {
            processes = nil
        }

        if !isReadingVolumes, now - lastVolumesRead >= (modules.contains(.disk) ? 5 : 30) {
            isReadingVolumes = true
            lastVolumesRead = now
            volumeQueue.async { [weak self] in
                let volumes = DiskReader.volumes()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isReadingVolumes = false
                    self.objectWillChange.send()
                    self.disk.volumes = volumes
                    self.didReadVolumes = true
                    self.refreshLabel(.disk)
                }
            }
        }

        let enabled = UserDefaults.standard.object(forKey: SettingsKey.showBluetooth) as? Bool ?? true
        let interval: TimeInterval = modules.contains(.bluetooth) ? 10 : enabled ? 30 : 300
        guard !isReadingBluetooth, now - lastBluetoothRead >= interval else { return }
        isReadingBluetooth = true
        lastBluetoothRead = now
        bluetoothQueue.async { [weak self] in
            guard let self else { return }
            let sample = self.bluetoothReader.read()
            DispatchQueue.main.async {
                self.isReadingBluetooth = false
                self.objectWillChange.send()
                self.bluetooth = sample
                self.updateAvailability()
                self.refreshLabel(.bluetooth)
            }
        }
    }

    /// Rewrites the menu-bar labels from the latest readings, for example straight
    /// after the temperature unit changes rather than at the next tick.
    func refreshLabels() {
        for module in labels.keys { refreshLabel(module) }
    }

    private func refreshLabel(_ module: Module) {
        labels[module]?.update(symbol: module.liveSymbol(self), text: module.reading(self),
                               spoken: module.spokenReading(self),
                               stacked: module == .network
                                  ? ["↓" + Format.compactRate(network.downRate), "↑" + Format.compactRate(network.upRate)]
                                  : nil)
    }

    private func updateAvailability() {
        var modules: Set<Module> = [.cpu, .memory, .disk, .network]
        if !gpu.gpus.isEmpty { modules.insert(.gpu) }
        if battery != nil { modules.insert(.battery) }
        if sensors != nil { modules.insert(.sensors) }
        if bluetooth != nil { modules.insert(.bluetooth) }
        if modules != availability.modules { availability.modules = modules }
    }

    private static func push(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > historyLength {
            history.removeFirst(history.count - historyLength)
        }
    }
}
