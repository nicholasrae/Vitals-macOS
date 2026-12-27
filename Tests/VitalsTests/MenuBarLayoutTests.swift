@testable import Vitals
import SwiftUI
import XCTest

final class MenuBarLayoutTests: XCTestCase {
    @MainActor func testShortPopoverDoesNotExpandToFillPreviousTabHeight() async {
        let view = PopoverScaffold(title: "Overview", symbol: "square.grid.2x2", headline: "",
                                   tint: .gray, showsHeader: false) {
            Color.clear.frame(height: 120)
        }
        .fitsMenuBarWindow()
        let renderer = ImageRenderer(content: view)
        func height(proposed: CGFloat?) -> CGFloat {
            renderer.proposedSize = ProposedViewSize(width: 336, height: proposed)
            var result: CGFloat = 0
            renderer.render { size, _ in result = size.height }
            return result
        }
        let ideal = height(proposed: nil)
        XCTAssertGreaterThan(ideal, 120)
        XCTAssertEqual(height(proposed: 700), ideal, accuracy: 0.5)
    }

    @MainActor func testStaleNoticeFitsInBothMenuLayouts() async {
        var stalled = SamplingState()
        XCTAssertTrue(stalled.begin(at: 0))
        XCTAssertFalse(stalled.begin(at: 15))
        let monitor = Monitor(sampling: stalled)
        func checkSize(_ view: some View) {
            let renderer = ImageRenderer(content: view.fitsMenuBarWindow().environmentObject(monitor))
            renderer.proposedSize = ProposedViewSize(width: 336, height: 700)
            renderer.render { size, _ in
                XCTAssertEqual(size.width, 336, accuracy: 0.5)
                XCTAssertGreaterThan(size.height, 100)
                XCTAssertLessThan(size.height, 700)
            }
        }
        checkSize(ModulePopover(module: .network))
        checkSize(CombinedPopover(modules: [.cpu, .memory, .disk, .network]))
    }

    func testSeparateModeKeepsAnEntryPointWhenLastReadingDisappears() {
        let unavailable = MenuBarLayout(modules: [], first: "bluetooth", second: "gpu", combined: false)
        XCTAssertTrue(unavailable.usesCombinedItem)
        XCTAssertTrue(unavailable.pins.isEmpty)

        let available = MenuBarLayout(modules: [.bluetooth], first: "bluetooth", second: "gpu", combined: false)
        XCTAssertFalse(available.usesCombinedItem)
        XCTAssertEqual(available.pins, [.bluetooth])
    }

    func testOptionalFirstPinReturnsWhenHardwareRecovers() {
        func layout(_ modules: [Module]) -> MenuBarLayout {
            MenuBarLayout(modules: modules, first: "sensors", second: "disk", combined: true)
        }
        let missing = layout([.cpu, .disk, .network])
        XCTAssertTrue(missing.usesCombinedItem)
        XCTAssertEqual(missing.pins, [.disk, .cpu])
        XCTAssertEqual(layout([.cpu, .disk, .network, .sensors]).pins, [.sensors, .disk])
    }

    func testDuplicateAndUnknownPinsUseDistinctVisibleReadings() {
        for raw in ["network", "missing"] {
            let layout = MenuBarLayout(modules: [.memory, .network], first: raw, second: "network", combined: true)
            XCTAssertEqual(layout.pins, [.network, .memory])
        }
    }

    func testChangingPinsSwapsOrReplacesTheDisplayedPair() {
        let layout = MenuBarLayout(modules: [.cpu, .memory, .network], first: "network", second: "gpu", combined: true)
        XCTAssertEqual(layout.pins, [.network, .cpu])
        XCTAssertEqual(layout.selecting(.cpu, at: 0), [.cpu, .network])
        XCTAssertEqual(layout.selecting(.network, at: 1), [.cpu, .network])
        XCTAssertEqual(layout.selecting(.memory, at: 0), [.memory, .cpu])
        XCTAssertEqual(layout.selecting(.memory, at: 1), [.network, .memory])
        XCTAssertEqual(layout.selecting(.gpu, at: 0), layout.pins)
    }
}
