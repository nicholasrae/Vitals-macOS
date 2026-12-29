#if MONITORING_ONLY
// SwiftPM also builds executable targets during tests. A monitoring build
// never includes this target in the app or accepts a helper command.
import Darwin
exit(EXIT_FAILURE)
#else
// Vitals fan helper.
//
// Installed setuid-root so Vitals can change fan speeds, which the system only
// allows as root. It is deliberately tiny: it takes no input except the commands
// below, clamps every speed to the fan's own minimum and maximum, and touches
// nothing but the fan keys.
//
//   version              print the helper version
//   set <fan> <rpm>      hold a fan at a speed (clamped to its limits)
//   auto                 hand every fan back to macOS
//   watch <pid>          wait for the parent app to exit, then do `auto`

import Darwin
import Foundation
import SMCKit

let helperVersion = "2"

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

struct Fans {
    let smc: SMC
    let count: Int
    private let parent = FanHelperParent()

    init?() {
        guard let smc = SMC(),
              let count = SMC.fanCount(smc.key(named: "FNum").flatMap(smc.read)), count > 0 else { return nil }
        self.smc = smc
        self.count = count
    }

    /// The per-fan mode key is "F0Md" on most Macs and "F0md" on some newer ones.
    private func modeKey(_ fan: Int) -> SMC.Key? {
        smc.key(named: "F\(fan)Md") ?? smc.key(named: "F\(fan)md")
    }

    /// Intel Macs use one bitmask for all fans instead of per-fan mode keys.
    private var forceMask: SMC.Key? { smc.key(named: "FS! ") }
    /// Some Apple silicon Macs need this set before they accept manual mode.
    private var unlockKey: SMC.Key? { smc.key(named: "Ftst") }

    private func setForced(_ fan: Int, _ forced: Bool) -> Bool {
        if let mode = modeKey(fan) {
            if !forced {
                _ = smc.write(mode, value: 0)
                return smc.read(mode) == 0
            }
            if smc.write(mode, value: 1) { return true }
            guard parent.isAlive, let unlock = unlockKey, smc.write(unlock, value: 1) else { return false }
            // After unlocking, the controller can take a few seconds to accept manual mode.
            for _ in 0..<60 {
                guard parent.isAlive else { return false }
                if smc.write(mode, value: 1) { return true }
                usleep(100_000)
            }
            return false
        }
        if let mask = forceMask, let raw = smc.read(mask), let current = UInt16(exactly: raw) {
            let bit = UInt16(1) << UInt16(fan)
            let value = forced ? current | bit : current & ~bit
            let written = smc.write(mask, value: Double(value))
            if forced { return written }
            guard let rawMask = smc.read(mask), let readback = UInt16(exactly: rawMask) else { return false }
            return readback & bit == 0
        }
        return false
    }

    func set(fan: Int, rpm: Double) {
        guard fan >= 0, fan < count else { fail("No such fan.") }
        let minimum = smc.key(named: "F\(fan)Mn").flatMap(smc.read)
        let maximum = smc.key(named: "F\(fan)Mx").flatMap(smc.read)
        guard let limits = SMC.fanLimits(minimum: minimum, maximum: maximum) else {
            fail("Can't read this fan's limits.")
        }
        let clamped = min(limits.upperBound, max(limits.lowerBound, rpm.rounded()))
        // Check the target encoding before switching modes. A narrow encoding may
        // otherwise silently clip the speed below this fan's permitted range.
        guard let target = smc.key(named: "F\(fan)Tg"),
              let bytes = SMC.encode(clamped, type: target.type), bytes.count == Int(target.size),
              SMC.decode(bytes, type: target.type) == clamped else {
            fail("This Mac can't represent the requested fan speed.", code: 3)
        }
        // A failed unlock or target write can leave a partial change behind.
        // Restore here even if the caller has already quit.
        guard parent.writeWhileAlive({ setForced(fan, true) }) else {
            recoverAutomatic()
            fail("This Mac refused manual fan mode.", code: 3)
        }
        guard parent.writeWhileAlive({ smc.write(target, bytes: bytes) }) else {
            recoverAutomatic()
            fail("This Mac refused the fan speed.", code: 3)
        }
        print(Int(clamped))
    }

    func automatic() -> Bool {
        FanRecovery.releaseAll(count: count, release: { setForced($0, false) }) {
            guard let unlock = unlockKey else { return true }
            _ = smc.write(unlock, value: 0)
            return smc.read(unlock) == 0
        }
    }
}

/// When the app cannot retry for us, reopen the controller on every attempt.
/// A late manual write interrupted by parent exit needs this same protection.
func recoverAutomatic() {
    let ok = FanRecovery.retry(until: .now() + 2) { Fans()?.automatic() == true }
    if !ok { fail("Couldn't confirm automatic control of every fan.", code: 3) }
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments == ["version"] {
    print(helperVersion)
    exit(0)
}

guard geteuid() == 0 else { fail("The fan helper isn't installed with administrator rights.", code: 2) }

switch arguments.first {
case "set":
    guard arguments.count == 3, let fan = Int(arguments[1]), let rpm = Double(arguments[2]), rpm.isFinite else {
        fail("usage: set <fan> <rpm>")
    }
    guard let fans = Fans() else { fail("Can't read fan information.", code: 3) }
    fans.set(fan: fan, rpm: rpm)

case "auto":
    guard arguments.count == 1 else { fail("usage: auto") }
    // The app owns retries for this command so it can bound the entire hand-back.
    guard Fans()?.automatic() == true else { fail("Couldn't confirm automatic control of every fan.", code: 3) }

case "watch":
    guard arguments.count == 2, let pid = pid_t(arguments[1]), pid > 1 else { fail("usage: watch <pid>") }
    // Safety net: if Vitals quits or crashes while a fan is held, give control back.
    signal(SIGHUP, SIG_IGN)
    let released = FanRecovery.afterExit(of: FanHelperParent(pid: pid)) { Fans()?.automatic() == true }
    if !released { fail("Couldn't confirm automatic control of every fan.", code: 3) }

default:
    fail("usage: version | set <fan> <rpm> | auto | watch <pid>")
}
#endif
