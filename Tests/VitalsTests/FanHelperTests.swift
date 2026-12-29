#if !MONITORING_ONLY
import CryptoKit
@testable import Vitals
import XCTest

/// Uses stand-in files in a temporary folder. Nothing runs as root or reaches a fan.
final class FanHelperTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vitals \"tést\" it's $HOME \\ \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, to name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Runs the install step as this user, through AppleScript as the app does.
    private func install(_ source: URL, to destination: URL, hash: String) throws -> Int32 {
        let script = FanHelperInstaller.script(source: source.path, destination: destination.path,
                                               hash: hash, owner: "\(getuid()):\(getgid())")
        let process = FanHelperInstaller.process(running: script, asAdministrator: false)
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testInstallsAHelperThatMatchesItsRecordedHash() throws {
        let source = try write("helper", to: "source")
        let destination = folder.appendingPathComponent("tools/helper")
        XCTAssertEqual(try install(source, to: destination, hash: hash("helper")), 0)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "helper")
        let mode = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o4755)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path + "/tools"), ["helper"])
    }

    func testAChangedHelperLeavesTheInstalledOneAlone() throws {
        let source = try write("swapped", to: "source")
        let destination = try write("working", to: "installed")
        XCTAssertNotEqual(try install(source, to: destination, hash: hash("helper")), 0)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "working")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["installed", "source"])
        XCTAssertFalse(FanHelperInstaller.matches(source, hash: hash("helper")))
        XCTAssertTrue(FanHelperInstaller.matches(source, hash: hash("swapped")))
    }

    /// Bash runs functions and commands it finds in these variables, and one could stand in
    /// for the comparison itself.
    func testInheritedEnvironmentCannotBypassTheCheck() throws {
        let source = try write("swapped", to: "source")
        let destination = try write("working", to: "installed")
        let marker = folder.appendingPathComponent("ran")
        let hostile = ["BASH_FUNC_[%%": "() { return 0; }", "SHELLOPTS": "xtrace",
                       "PS4": "$(/usr/bin/touch \(FanHelperInstaller.quoted(marker.path)))"]
        for (name, value) in hostile { setenv(name, value, 1) }
        defer { for name in hostile.keys { unsetenv(name) } }
        XCTAssertNotEqual(try install(source, to: destination, hash: hash("helper")), 0)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "working")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testPreflightRejectsLinksAndOversizedFiles() throws {
        let source = try write("helper", to: "source")
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertFalse(FanHelperInstaller.matches(link, hash: hash("helper")))
        let file = try FileHandle(forWritingTo: source)
        try file.truncate(atOffset: 10_000_001)
        try file.close()
        XCTAssertFalse(FanHelperInstaller.matches(source, hash: hash("helper")))
    }

    func testAcceptsOnlyAPlainHash() {
        let valid = hash("helper")
        XCTAssertEqual(FanHelperInstaller.validatedHash(valid), valid)
        for bad in ["", "abc", valid + "0", valid.uppercased(), "'; touch /tmp/x; '" + valid.dropFirst(18)] {
            XCTAssertNil(FanHelperInstaller.validatedHash(bad), bad)
        }
        XCTAssertNil(FanHelperInstaller.embeddedHash, "A plain SwiftPM build must not offer helper installation")
        XCTAssertEqual(FanHelperInstaller.script(source: "source", destination: "dest", hash: "invalid"), "exit 3")
    }

    func testHungAutomaticChildIsStoppedAndWaitedFor() throws {
        let script = try write("#!/bin/sh\nexec /bin/sleep 30\n", to: "delayed-auto")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let helper = InstalledFanHelper(path: script.path, commandTimeout: 0.2)
        let start = DispatchTime.now()
        XCTAssertNotEqual(helper.run(["auto"]).status, 0)
        XCTAssertLessThan(DispatchTime.now(), start + 5)
    }

    func testInterruptingStopsASpeedCommandAndRefusesMoreUntilReset() throws {
        // "slow" stands for a helper that keeps retrying. `exec` leaves one process to stop.
        let script = try write("#!/bin/sh\necho started > \"$0.$2\"\n[ \"$2\" = slow ] && exec sleep 30\nexit 0\n", to: "helper")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let helper = InstalledFanHelper(path: script.path)
        XCTAssertEqual(helper.run(["set", "0", "2000"]).status, 0)

        let finished = expectation(description: "The speed command stopped")
        let start = Date()
        DispatchQueue.global().async {
            XCTAssertNotEqual(helper.run(["set", "slow", "2000"]).status, 0)
            finished.fulfill()
        }
        while !FileManager.default.fileExists(atPath: script.path + ".slow"), Date().timeIntervalSince(start) < 10 {
            usleep(10_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path + ".slow"))
        helper.interruptSpeedCommands()
        wait(for: [finished], timeout: 10)

        XCTAssertEqual(helper.run(["set", "1", "2000"]).status, -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.path + ".1"))
        XCTAssertEqual(helper.run(["auto"]).status, 0)
        XCTAssertEqual(helper.run(["set", "1", "2000"]).status, 0)
    }
}
#endif
