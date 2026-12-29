#if !MONITORING_ONLY
import Darwin
import Dispatch

/// Used by the app's serialized worker and the orphaned helper. A failed
/// controller open, partial reset or temporary refusal can all be retried.
package enum FanRecovery {
    /// Start the retry clock after the monitored parent has gone away.
    package static func afterExit(of parent: FanHelperParent, now: () -> DispatchTime = { .now() },
                                  pause: () -> Void = { usleep(100_000) },
                                  attempt: () -> Bool) -> Bool {
        parent.waitForExit()
        return retry(until: now() + 2, now: now, pause: pause, attempt: attempt)
    }

    package static func retry(until deadline: DispatchTime,
                              now: () -> DispatchTime = { .now() },
                              pause: () -> Void = { usleep(100_000) },
                              attempt: () -> Bool) -> Bool {
        for index in 0..<3 {
            if index > 0 {
                guard now() < deadline else { return false }
                pause()
                guard now() < deadline else { return false }
            }
            // Even if an interrupted write outlives the deadline, make one
            // release attempt as soon as the serial worker becomes available.
            if attempt() { return now() < deadline }
        }
        return false
    }

    /// Never short circuit a partial reset. Every fan and the controller
    /// unlock flag must get a chance to return to automatic on each pass.
    package static func releaseAll(count: Int, release: (Int) -> Bool,
                                   clearUnlock: () -> Bool) -> Bool {
        guard count > 0 else { return false }
        var released = true
        for fan in 0..<count where !release(fan) { released = false }
        return clearUnlock() && released
    }
}
#endif
