#if !MONITORING_ONLY
import Foundation

typealias HelperResult = (status: Int32, output: String, error: String)

enum HelperInstallation { case current, updateAvailable }

/// All fan commands go through this boundary. Tests substitute a recorder
/// so they can exercise controller state transitions without touching hardware.
protocol FanHelperClient {
    func installation(expectedHash: String?) -> HelperInstallation?
    func run(_ arguments: [String]) -> HelperResult
    /// Stops a running `set` and refuses new ones until the next `auto` starts.
    func interruptSpeedCommands()
    func startWatcher(onExit: @escaping () -> Void) -> Bool
    func stopWatcher()
}

final class InstalledFanHelper: FanHelperClient {
    static let installedPath = "/Library/PrivilegedHelperTools/app.vitals.fanhelper"
    private static let expectedVersion = "2"
    private let path: String
    private let commandTimeout: TimeInterval
    private var watcher: Process?
    /// Commands run on the controller's queue and are interrupted from the main thread.
    private let lock = NSLock()
    private var speedCommand: Process?
    private var refusesSpeeds = false

    init(path: String = installedPath, commandTimeout: TimeInterval = 1.5) {
        self.path = path
        self.commandTimeout = commandTimeout
    }

    func installation(expectedHash: String?) -> HelperInstallation? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let owner = (attributes?[.ownerAccountID] as? NSNumber)?.intValue
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        guard owner == 0, mode & 0o4000 != 0, mode & 0o022 == 0,
              attributes?[.type] as? FileAttributeType == .typeRegular else {
            return nil
        }
        let result = run(["version"])
        guard result.status == 0, ["1", Self.expectedVersion].contains(result.output) else { return nil }
        // Keep the v2 command protocol compatible with older apps. A previous
        // v2 helper may still use the polling watcher, so compare the binary too.
        if result.output == "1" { return .updateAvailable }
        guard let expectedHash,
              FanHelperInstaller.matches(URL(fileURLWithPath: path), hash: expectedHash) else {
            return .updateAvailable
        }
        return .current
    }

    func stopWatcher() {
        let old = watcher
        watcher = nil
        if let old, old.isRunning { old.terminate() }
    }

    /// Refuse holds unless a crash-recovery process started. If it quits early,
    /// stop manual control even when the current speed is unchanged.
    func startWatcher(onExit: @escaping () -> Void) -> Bool {
        if let watcher { return watcher.isRunning }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["watch", String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.watcher === finished else { return }
                self.watcher = nil
                onExit()
            }
        }
        do { try process.run() } catch { return false }
        watcher = process
        return process.isRunning
    }

    func interruptSpeedCommands() {
        let active = lock.withLock {
            refusesSpeeds = true
            return speedCommand
        }
        if let active, active.isRunning { active.terminate() }
    }

    /// Never hold the interruption lock during process launch. Check again
    /// after launch so an interruption during spawn cannot miss the child.
    /// The serial worker still waits for its exit before launching any reset.
    private func start(_ process: Process) throws {
        switch process.arguments?.first {
        case "set":
            if lock.withLock({ refusesSpeeds }) { throw CancellationError() }
            try process.run()
            let interrupted = lock.withLock {
                speedCommand = process
                return refusesSpeeds
            }
            if interrupted && process.isRunning { process.terminate() }
        case "auto":
            try process.run()
            lock.withLock { refusesSpeeds = false }
        default:
            try process.run()
        }
    }

    func run(_ arguments: [String]) -> HelperResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // The helper returns either a single value or a failure message.
        // Drain one stream so a full stderr cannot block the child behind stdout.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try start(process) } catch { return (-1, "", "") }
        defer { lock.withLock { if speedCommand === process { speedCommand = nil } } }

        // The manual-mode unlock loop may take six seconds. Interrupt sooner
        // on a hand-back. Never let another command start until this child exits.
        let timeout = arguments.first == "set" ? commandTimeout + 6 : commandTimeout
        let stop = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }

        var data = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(contentsOf: chunk.prefix(4096 - data.count))
        }
        process.waitUntilExit()
        let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let status = process.terminationStatus
        return status == 0 ? (0, message, "") : (status, "", message)
    }
}
#endif
