import AppKit
@testable import Vitals
import XCTest

final class WelcomeWindowTests: XCTestCase {
    private func openEvent(_ launchedAs: OSType?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let launchedAs {
            event.setParam(NSAppleEventDescriptor(enumCode: launchedAs), forKeyword: keyAEPropData)
        }
        return event
    }

    func testWelcomeWindowCanFollowAFullScreenSpace() {
        let behavior = WelcomeWindow.collectionBehavior
        XCTAssertTrue(behavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]))
        XCTAssertTrue(behavior.isDisjoint(with: [.canJoinAllSpaces, .fullScreenNone, .fullScreenPrimary]))
    }

    func testOnlyLoginLaunchesSkipTheWindow() {
        XCTAssertTrue(WelcomeWindow.isLoginLaunch(openEvent(keyAELaunchedAsLogInItem)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(openEvent(nil)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(openEvent(keyAELaunchedAsServiceItem)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(nil))
    }
}
