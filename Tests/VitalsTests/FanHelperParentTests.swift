#if !MONITORING_ONLY
import SMCKit
import XCTest

/// Only an inert child and a pipe. No installed helper or sensor hardware.
final class FanHelperParentTests: XCTestCase {
    private func withStandIn(_ test: (pid_t, FileHandle) throws -> Void) throws {
        let pipe = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        try test(child.processIdentifier, pipe.fileHandleForWriting)
    }

    func testWatcherWakesWhenOriginalProcessExits() throws {
        try withStandIn { pid, input in
            let registered = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                var checks = 0
                let owner = FanHelperParent(pid: pid) {
                    checks += 1
                    if checks == 2 { registered.signal() }
                    return pid
                }
                owner.waitForExit()
                finished.signal()
            }
            XCTAssertEqual(registered.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(finished.wait(timeout: .now() + 0.05), .timedOut)
            try input.close()
            XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
        }
    }

    func testWatcherDoesNotWaitForReusedPIDDuringRegistration() throws {
        try withStandIn { pid, _ in
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                var first = true
                let owner = FanHelperParent(pid: pid) {
                    defer { first = false }
                    // The PID still exists but no longer belongs to our parent.
                    return first ? pid : 1
                }
                owner.waitForExit()
                finished.signal()
            }
            XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
        }
    }

    func testLateWriteRequiresAnotherResetAndOrphanCannotRetry() {
        var parent: pid_t = 42
        let owner = FanHelperParent(pid: parent) { parent }
        XCTAssertTrue(owner.writeWhileAlive { true })
        XCTAssertFalse(owner.writeWhileAlive { false })
        XCTAssertFalse(owner.writeWhileAlive {
            parent = 1  // The watcher reset while a slow write was in progress.
            return true
        })
        XCTAssertFalse(owner.writeWhileAlive {
            XCTFail("An orphaned speed command must not write again")
            return true
        })
        XCTAssertFalse(FanHelperParent(pid: 1, currentPID: { 1 }).isAlive)
    }
}
#endif
