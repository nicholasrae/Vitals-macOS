#if !MONITORING_ONLY
import Darwin

/// The app spawns each helper directly. Once that parent exits, getppid()
/// changes even if the OS immediately reuses the app's old process ID.
package struct FanHelperParent {
    private let pid: pid_t
    private let currentPID: () -> pid_t

    package init(pid: pid_t = getppid(), currentPID: @escaping () -> pid_t = getppid) {
        self.pid = pid
        self.currentPID = currentPID
    }

    package var isAlive: Bool { pid > 1 && currentPID() == pid }

    /// The watcher can restore automatic mode while a previous write is still
    /// in flight. If that write finishes late, its caller must restore again.
    package func writeWhileAlive(_ write: () -> Bool) -> Bool {
        isAlive && write() && isAlive
    }

    /// Only wait for the actual parent. A registration or wait error must
    /// return immediately so the caller can release the fans and exit.
    package func waitForExit() {
        guard isAlive else { return }
        let queue = kqueue()
        guard queue >= 0 else { return }
        defer { close(queue) }

        var event = kevent64_s()
        event.ident = UInt64(pid)
        event.filter = Int16(EVFILT_PROC)
        event.flags = UInt16(EV_ADD | EV_ONESHOT)
        event.fflags = NOTE_EXIT
        // Check again after registration in case the parent exited in between.
        // The kernel now tracks that process instance, not a numeric PID.
        guard kevent64(queue, &event, 1, nil, 0, 0, nil) == 0, isAlive else { return }
        while kevent64(queue, nil, 0, &event, 1, 0, nil) == -1 && errno == EINTR {}
    }
}
#endif
