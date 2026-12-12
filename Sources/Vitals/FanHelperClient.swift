#if !MONITORING_ONLY
import Foundation

typealias HelperResult = (status: Int32, output: String, error: String)

/// All fan commands go through this boundary. Tests substitute a recorder
/// so they can exercise controller state transitions without touching hardware.
protocol FanHelperClient {
    func version() -> String?
    func run(_ arguments: [String]) -> HelperResult
    func startWatcher(onExit: @escaping () -> Void) -> Bool
    func stopWatcher()
}

final class InstalledFanHelper: FanHelperClient {
    static let installedPath = "/Library/PrivilegedHelperTools/app.vitals.fanhelper"
    private static let expectedVersion = "2"
    private var watcher: Process?

    func version() -> String? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Self.installedPath)
        let owner = (attributes?[.ownerAccountID] as? NSNumber)?.intValue
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        guard owner == 0, mode & 0o4000 != 0, mode & 0o022 == 0,
              attributes?[.type] as? FileAttributeType == .typeRegular else {
            return nil
        }
        let result = run(["version"])
        return result.status == 0 && ["1", Self.expectedVersion].contains(result.output)
            ? result.output : nil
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
        process.executableURL = URL(fileURLWithPath: Self.installedPath)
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

    func run(_ arguments: [String]) -> HelperResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.installedPath)
        process.arguments = arguments
        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        do { try process.run() } catch { return (-1, "", "") }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        func text(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (process.terminationStatus, text(outputData), text(errorData))
    }
}
#endif
