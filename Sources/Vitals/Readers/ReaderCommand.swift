import Darwin
import Foundation

/// One per serial reader queue. Drain while the command is running so a full
/// pipe can't block its exit. Both EOF and a successful exit must meet the same
/// deadline: a child can close stdout early or leave it open in a subprocess.
final class ReaderCommand {
    private var stopping: Process?

    func output(_ executable: String, arguments: [String], environment: [String: String]? = nil,
                timeout: TimeInterval, byteLimit: Int = 8 * 1024 * 1024) -> Data? {
        // A process stuck in a system call may not respond to SIGTERM right away.
        // Don't accumulate another one on every sampling tick.
        guard stopping?.isRunning != true else { return nil }
        stopping = nil

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let deadline = DispatchTime.now() + timeout
        do { try process.run() } catch { return nil }

        guard let data = drain(reader.fileDescriptor, until: deadline, limit: byteLimit),
              exited.wait(timeout: deadline) == .success else {
            if process.isRunning {
                process.terminate()
                stopping = process
            }
            return nil
        }
        return process.terminationStatus == 0 ? data : nil
    }

    private func drain(_ fd: Int32, until deadline: DispatchTime, limit: Int) -> Data? {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var data = Data()
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { return nil }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            let milliseconds = Int32(clamping: (remaining + 999_999) / 1_000_000)
            let ready = poll(&descriptor, 1, milliseconds)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, descriptor.revents & Int16(POLLIN | POLLHUP) != 0 else { return nil }

            // A pipe has a single reader. Even on hangup, drain the last bytes.
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 { return data }
            guard count > 0, count <= limit - data.count else { return nil }
            data.append(buffer, count: count)
        }
    }
}
