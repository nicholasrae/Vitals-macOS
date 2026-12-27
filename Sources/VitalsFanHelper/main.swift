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

    init() {
        guard let smc = SMC() else { fail("Can't reach the sensor controller.") }
        self.smc = smc
        guard let count = SMC.fanCount(smc.key(named: "FNum").flatMap(smc.read)) else {
            fail("Can't read the number of fans.")
        }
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
            if smc.write(mode, value: forced ? 1 : 0) { return true }
            guard forced, parent.isAlive, let unlock = unlockKey, smc.write(unlock, value: 1) else { return false }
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
            return smc.write(mask, value: Double(value))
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
            automatic()
            fail("This Mac refused manual fan mode.", code: 3)
        }
        guard parent.writeWhileAlive({ smc.write(target, bytes: bytes) }) else {
            automatic()
            fail("This Mac refused the fan speed.", code: 3)
        }
        print(Int(clamped))
    }

    func automatic() {
        var ok = true
        for fan in 0..<count where !setForced(fan, false) { ok = false }
        if let unlock = unlockKey, !smc.write(unlock, value: 0), smc.read(unlock) != 0 { ok = false }
        if !ok { fail("Couldn't return every fan to automatic.", code: 3) }
    }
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
    Fans().set(fan: fan, rpm: rpm)

case "auto":
    guard arguments.count == 1 else { fail("usage: auto") }
    Fans().automatic()

case "watch":
    guard arguments.count == 2, let pid = pid_t(arguments[1]), pid > 1 else { fail("usage: watch <pid>") }
    // Safety net: if Vitals quits or crashes while a fan is held, give control back.
    signal(SIGHUP, SIG_IGN)
    FanHelperParent(pid: pid).waitForExit()
    Fans().automatic()

default:
    fail("usage: version | set <fan> <rpm> | auto | watch <pid>")
}
#endif
