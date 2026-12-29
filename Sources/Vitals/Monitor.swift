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
    static let developerView = "showDeveloperView"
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
    static let hideWelcomeWindow = "hideWelcomeWindow"
}

/// Which modules this Mac has the hardware for. It changes rarely, so the menu-bar
/// scenes and Settings watch this instead of every reading.
final class ModuleAvailability: ObservableObject {
    @Published fileprivate(set) var modules: Set<Module> = [.cpu, .memory, .disk, .network]

    func contains(_ module: Module) -> Bool { modules.contains(module) }
}

/// macOS redraws the item on every menu bar, so publish only when the visible or spoken label changes.
final class MenuBarLabelState: ObservableObject {
    @Published private(set) var symbol = "circle"
    @Published private(set) var text = ""
    private(set) var spoken = ""
    /// Two short lines drawn one above the other instead of `text` (network's down
    /// and up rates), so the item keeps one width however the numbers change.
    private(set) var stacked: [String]?

    fileprivate func update(symbol: String, text: String, spoken: String, stacked: [String]? = nil) {
        if self.symbol == symbol, self.text == text, self.spoken != spoken || self.stacked != stacked {
            objectWillChange.send()
        }
        self.spoken = spoken
        self.stacked = stacked
        if symbol != self.symbol { self.symbol = symbol }
        if text != self.text { self.text = text }
    }
}

/// Samples every module on a timer and publishes the latest values plus short histories.
///
/// Fast readers share a timer, but each has its own in-flight slot. Process,
/// volume and Bluetooth results arrive independently on their own schedules.
final class Monitor: ObservableObject {
    static let shared: Monitor = {
        let monitor = Monitor()
        let stored = UserDefaults.standard.double(forKey: SettingsKey.refreshInterval)
        monitor.start(interval: stored > 0 ? stored : 2)
        return monitor
    }()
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

    private(set) var trends = OverviewTrends()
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
    private lazy var networkReader = NetworkReader()
    private let batteryReader = BatteryReader()
    private let processReader = ProcessReader()
    private let gpuReader = GPUReader()
    private let bluetoothReader = BluetoothReader()
    /// Created on the sampling queue: discovering sensor keys takes about half a second.
    private lazy var sensorReader = SensorReader()

    private let queue = DispatchQueue(label: "vitals.sampling", qos: .utility, attributes: .concurrent)
    // These three operations can block independently. Only one of each can be
    // in flight, even when the user changes tabs faster than reads complete.
    private let processQueue = DispatchQueue(label: "vitals.processes", qos: .utility)
    private let bluetoothQueue = DispatchQueue(label: "vitals.bluetooth", qos: .utility)
    private let volumeQueue = DispatchQueue(label: "vitals.volumes", qos: .utility)
    private var timer: Timer?
    private var sampling: FastSampling
    private var wakeObserver: AnyCancellable?
    private var wakeGeneration = 0
    private var notificationPending = false
    private var volumeSampling: SamplingState
    private var bluetoothSchedule = BluetoothSchedule()
    private var isReadingProcesses = false
    private var isReadingBluetooth = false
    func isStale(_ module: Module) -> Bool { sampling.isStale(module) }
    var volumesAreStale: Bool { volumeSampling.isStale }
    var bluetoothIsStale: Bool {
        bluetooth != nil && bluetoothSchedule.isStale(at: ProcessInfo.processInfo.systemUptime)
    }

    // Menu labels and the fan controller have dedicated publishers. Only notify
    // the larger SwiftUI trees while a window displaying readings is open.
    let objectWillChange = ObservableObjectPublisher()
    weak var island: IslandState?

    enum Page: Hashable {
        case overview, detail(Module), sensorSettings, developer
    }

    final class Popover: NSObject {
        weak var window: NSWindow?
        var page: Page?
    }
    private let popovers = NSHashTable<Popover>.weakObjects()
    private var visiblePages: Set<Page> {
        Set(popovers.allObjects.compactMap { $0.window?.isVisible == true ? $0.page : nil })
    }

    private func refreshViews() {
        if island?.expanded == true || island?.showsReadings == true || !visiblePages.isEmpty {
            objectWillChange.send()
        }
    }

    /// Constructing a snapshot for a preview or test never starts hardware reads.
    init(sampling: SamplingState = SamplingState(), volumes: SamplingState = SamplingState()) {
        self.sampling = FastSampling(initial: sampling)
        volumeSampling = volumes
        refreshLabels()
    }

    func start(interval: TimeInterval) {
        timer?.invalidate()
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.restartAfterWake() }
        }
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
        // A retained window may have missed several ticks while hidden.
        // Defer publishing until after the current SwiftUI layout pass.
        if popover.window?.isVisible == true {
            DispatchQueue.main.async { [weak self] in self?.refreshViews() }
        }
        // Opening a tab should fill in details immediately without injecting
        // an extra, potentially very short interval into every rate chart.
        if timer != nil { refreshDetails() }
    }

    func restartAfterWake() {
        wakeGeneration += 1
        sampling.invalidate()
        volumeSampling.invalidate()
        bluetoothSchedule = BluetoothSchedule()
        bluetooth = nil
        processes = nil
        for module in FastSampling.modules { clearHistory(module) }
        refreshViews()
        refreshLabels()
        if timer != nil { sample() }
    }

    private func sample() {
        refreshDetails()
        request(.cpu, read: { monitor, reset in
            if reset { monitor.cpuReader.resetBaseline() }
            return monitor.cpuReader.read()
        }) { $0.recordCPU($1, at: $2) }
        request(.memory, read: { monitor, _ in monitor.memoryReader.read() }) { $0.recordMemory($1, at: $2) }
        request(.disk, read: { monitor, reset in
            if reset { monitor.diskReader.resetBaseline() }
            return monitor.diskReader.read()
        }) { $0.recordDisk($1, at: $2) }
        request(.network, read: { monitor, reset in
            if reset { monitor.networkReader.resetBaseline() }
            return monitor.networkReader.read()
        }) { monitor, value, _ in
            monitor.recordNetwork(value)
        }
        request(.battery, read: { monitor, _ in monitor.batteryReader.read() }) { monitor, value, _ in
            monitor.battery = value
        }
        request(.gpu, read: { monitor, _ in monitor.gpuReader.read() }) { monitor, value, _ in
            monitor.gpu = value
            if value.gpus.isEmpty { monitor.clearHistory(.gpu) }
            else { Self.push(value.utilization, to: &monitor.gpuHistory) }
        }
        #if !MONITORING_ONLY
        let sensorStart = DispatchTime.now()
        #endif
        request(.sensors, read: { monitor, _ in monitor.sensorReader?.read() }) { monitor, sample, time in
            monitor.recordSensors(sample, at: time)
            #if !MONITORING_ONLY
            monitor.sensorUpdates.send((monitor.sensors, sensorStart))
            #endif
        }
    }

    /// Main-thread admission and completion serialize access to each stateful
    /// reader, including when the refresh interval changes during a read.
    func request<Value>(_ module: Module, read: @escaping (Monitor, Bool) -> Value,
                        accept: @escaping (Monitor, Value, TimeInterval) -> Void) {
        let wasStale = isStale(module)
        let started = ProcessInfo.processInfo.systemUptime
        let allowed = sampling.begin(module, at: started)
        let reset = isStale(module)
        if !wasStale && reset { discardResult(module) }
        guard allowed else { return }
        let generation = wakeGeneration
        queue.async { [weak self] in
            guard let self else { return }
            let value = read(self, reset)
            DispatchQueue.main.async {
                let valid = self.sampling.finish(module, at: ProcessInfo.processInfo.systemUptime)
                // A pre-sleep read must free its slot without signaling a new
                // sensor loss to fan control or replacing post-wake data.
                guard self.wakeGeneration == generation else { return }
                guard valid else { self.discardResult(module); return }
                accept(self, value, started)
                if module == .battery || module == .gpu || module == .sensors { self.updateAvailability() }
                if module != .disk { self.refreshLabel(module) }
                self.scheduleRefresh()
            }
        }
    }

    private func scheduleRefresh() {
        // Coalesce completions on the same main-loop turn. No additional timer.
        guard !notificationPending else { return }
        notificationPending = true
        DispatchQueue.main.async { [weak self] in
            self?.notificationPending = false
            self?.refreshViews()
        }
    }

    private func discardResult(_ module: Module) {
        clearHistory(module)
        refreshLabel(module)
        scheduleRefresh()
        #if !MONITORING_ONLY
        if module == .sensors { sensorUpdates.send((nil, .now())) }
        #endif
    }

    private func clearHistory(_ module: Module) {
        switch module {
        case .cpu: cpuHistory.removeAll()
        case .memory: memoryHistory.removeAll()
        case .disk: readHistory.removeAll(); writeHistory.removeAll()
        case .network: downHistory.removeAll(); upHistory.removeAll()
        case .gpu: gpuHistory.removeAll()
        case .sensors: temperatureHistory.removeAll()
        default: break
        }
        trends.reset(module)
    }

    func recordCPU(_ value: CPUSample, at time: TimeInterval) {
        cpu = value
        guard value.hasUsage else { clearHistory(.cpu); return }
        Self.push(value.total, to: &cpuHistory)
        trends.cpu.append(value.total, at: time)
    }

    func recordMemory(_ value: MemorySample, at time: TimeInterval) {
        memory = value
        if value.hasUsage { Self.push(value.usedFraction, to: &memoryHistory) }
        else { memoryHistory.removeAll() }
        trends.swap.append(value.swapUsed.map { Double($0) }, at: time)
    }

    func recordNetwork(_ value: NetworkSample) {
        network = value
        guard value.hasRates else { clearHistory(.network); return }
        Self.push(value.downRate, to: &downHistory)
        Self.push(value.upRate, to: &upHistory)
    }

    func recordDisk(_ value: DiskSample, at time: TimeInterval) {
        let volumes = disk.volumes
        disk = value
        disk.volumes = volumes
        guard value.hasRates else { clearHistory(.disk); return }
        Self.push(value.readRate, to: &readHistory)
        Self.push(value.writeRate, to: &writeHistory)
        trends.writes.append(value.writeRate, at: time)
    }

    func recordSensors(_ value: SensorSample?, at time: TimeInterval) {
        let last = sensors?.headlineReading
        sensors = value.flatMap { $0.isEmpty ? nil : $0 }
        guard let reading = sensors?.headlineReading else { clearHistory(.sensors); return }
        if last?.name != reading.name || last?.sourceKeys != reading.sourceKeys {
            clearHistory(.sensors)
        }
        Self.push(reading.value, to: &temperatureHistory)
        trends.temperature.append(reading.value, at: time)
    }

    static func wantsProcesses(_ pages: Set<Page>) -> Bool {
        !pages.isDisjoint(with: [.detail(.cpu), .detail(.memory), .developer])
    }

    private func refreshProcesses(_ pages: Set<Page>) {
        guard Self.wantsProcesses(pages) else { processes = nil; return }
        let developer = pages.contains(.developer)
        if !developer {
            processes?.developerGroups = nil
            processes?.developerSampledAt = nil
        }
        guard !isReadingProcesses else { return }
        isReadingProcesses = true
        let generation = wakeGeneration
        processQueue.async { [weak self] in
            guard let self else { return }
            let sample = self.processReader.read(includeDeveloperGroups: developer)
            DispatchQueue.main.async {
                self.isReadingProcesses = false
                let current = self.visiblePages
                guard Self.wantsProcesses(current) else { self.processes = nil; return }
                guard generation == self.wakeGeneration, current.contains(.developer) == developer else {
                    self.refreshProcesses(current)
                    return
                }
                self.refreshViews()
                self.processes = sample
            }
        }
    }

    private func refreshDetails() {
        let now = ProcessInfo.processInfo.systemUptime
        let pages = visiblePages
        refreshProcesses(pages)

        let wasStale = volumesAreStale
        if volumeSampling.begin(at: now, minimumInterval: pages.contains(.detail(.disk)) ? 5 : 30) {
            volumeQueue.async { [weak self] in
                let volumes = DiskReader.volumes()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.refreshViews()
                    guard self.volumeSampling.finish(at: ProcessInfo.processInfo.systemUptime) else {
                        self.refreshLabel(.disk)
                        return
                    }
                    self.disk.volumes = volumes
                    self.didReadVolumes = true
                    self.refreshLabel(.disk)
                }
            }
        } else if volumesAreStale != wasStale {
            refreshViews()
            refreshLabel(.disk)
        }

        // A report that never returns must still retire the old menu label.
        if bluetoothIsStale { refreshLabel(.bluetooth) }
        guard !isReadingBluetooth,
              bluetoothSchedule.shouldRead(at: now, defaults: .standard, available: availability.modules,
                                           overview: pages.contains(.overview),
                                           detail: pages.contains(.detail(.bluetooth))) else { return }
        isReadingBluetooth = true
        let generation = wakeGeneration
        bluetoothQueue.async { [weak self] in
            guard let self else { return }
            let sample = self.bluetoothReader.read()
            DispatchQueue.main.async {
                self.isReadingBluetooth = false
                guard self.wakeGeneration == generation else { return }
                self.refreshViews()
                self.bluetooth = sample
                if sample != nil {
                    self.bluetoothSchedule.receivedReport(at: ProcessInfo.processInfo.systemUptime)
                }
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
                               stacked: module == .network && network.hasRates && !isStale(.network)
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
