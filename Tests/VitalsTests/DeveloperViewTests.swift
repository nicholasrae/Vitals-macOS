@testable import Vitals
import XCTest

final class DeveloperViewTests: XCTestCase {
    func testNoDeveloperGroupingByDefault() {
        let sample = ProcessReader.parse("    1  12.0  1024 swift-frontend")
        XCTAssertEqual(sample.topCPU.first?.name, "swift-frontend")
        XCTAssertNil(sample.developerGroups)
        XCTAssertNil(sample.developerSampledAt)
    }

    func testUsesAllProcessesBeforeTakingTopLists() throws {
        let sample = ProcessReader.parse("""
            1  99.0   8000 Xcode
            2  60.5   4000 swift-frontend
            3  40.0   1000 swift-frontend
            4   9.5    100 swiftc
            5  12.0   2000 Simulator
            6   2.0    100 launchd_sim
        """, limit: 1, includeDeveloperGroups: true)
        XCTAssertEqual(sample.topCPU.map(\.name), ["Xcode"])
        XCTAssertEqual(sample.topMemory.map(\.name), ["Xcode"])
        let groups = try XCTUnwrap(sample.developerGroups)
        XCTAssertEqual(groups.map(\.name), ["Swift", "Xcode", "Simulator"])
        let swift = try XCTUnwrap(groups.first)
        XCTAssertEqual(swift.count, 3)
        XCTAssertEqual(swift.cpu, 110)
        XCTAssertEqual(swift.memory, 5100 * 1024)
        XCTAssertEqual(swift.executables, ["swift-frontend": 2, "swiftc": 1])
        XCTAssertEqual(groups.last?.count, 2)
        XCTAssertEqual(DeveloperGroup.totalResidentSize(of: groups), 15_200 * 1024)
    }

    func testSharedRuntimesAndSubstringsStayUnassigned() throws {
        let sample = ProcessReader.parse("""
            1   10.0  20 node
            2   20.0  20 python
            3   30.0  20 zsh
            4   40.0  20 my-Xcode
            5   50.0  20 codex unrelated
            6   60.0  20 /path/to/swift
            7   10.0  20 T3 Code
            8   10.0  20 codex
            9   10.0  20 ollama
           10   10.0  20 claude
        """, includeDeveloperGroups: true)
        let groups = try XCTUnwrap(sample.developerGroups)
        XCTAssertEqual(groups.map(\.name), ["Claude CLI", "Codex", "Ollama", "T3 Code"])
        XCTAssertEqual(groups.flatMap { $0.executables.keys }.sorted(), ["T3 Code", "claude", "codex", "ollama"])
    }

    func testNoMatchesIsDifferentFromUnreadableData() throws {
        let noMatches = ProcessReader.parse("  1  10.0  20 node", includeDeveloperGroups: true)
        XCTAssertTrue(try XCTUnwrap(noMatches.developerGroups).isEmpty)
        let unavailable = ProcessReader.parse("invalid", includeDeveloperGroups: true)
        XCTAssertNotNil(unavailable.developerSampledAt)
        XCTAssertNil(unavailable.developerGroups)
    }

    func testOverflowingGroupIsUnavailable() {
        let rss = UInt64.max / 1024
        let sample = ProcessReader.parse("""
            1   10.0  \(rss) swiftc
            2   10.0  1 swiftc
        """, includeDeveloperGroups: true)
        XCTAssertNil(sample.developerGroups)
        XCTAssertEqual(sample.topCPU.count, 2)
    }

    func testTotalCannotOverflowAcrossGroups() throws {
        let sample = ProcessReader.parse("""
            1   10.0  \(UInt64.max / 1024) swiftc
            2   10.0  1 Xcode
        """, includeDeveloperGroups: true)
        let groups = try XCTUnwrap(sample.developerGroups)
        XCTAssertEqual(groups.count, 2)
        XCTAssertNil(DeveloperGroup.totalResidentSize(of: groups))
    }

    func testOldSnapshotAndClockRollbackAreNotPresentedAsCurrent() {
        let start = Date(timeIntervalSinceReferenceDate: 3600)
        let sample = ProcessSample(developerSampledAt: start)
        XCTAssertFalse(sample.developerIsStale(at: start.addingTimeInterval(10)))
        XCTAssertTrue(sample.developerIsStale(at: start.addingTimeInterval(SamplingState.deadline)))
        XCTAssertTrue(sample.developerIsStale(at: start.addingTimeInterval(-1)))
    }
}
