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

    func testOnlyLoginEventsAreTreatedAsLoginLaunches() {
        XCTAssertTrue(WelcomeWindow.isLoginLaunch(openEvent(keyAELaunchedAsLogInItem)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(openEvent(nil)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(openEvent(keyAELaunchedAsServiceItem)))
        XCTAssertFalse(WelcomeWindow.isLoginLaunch(nil))
    }

    func testWelcomeIsShownUntilExplicitlyHidden() throws {
        let suite = "WelcomeWindowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(WelcomeWindow.presentation(reopening: false, defaults: defaults), .welcome)
        XCTAssertEqual(WelcomeWindow.presentation(reopening: true, defaults: defaults), .welcome)

        defaults.set(true, forKey: SettingsKey.hideWelcomeWindow)
        let relaunched = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(WelcomeWindow.presentation(reopening: false, defaults: relaunched), .none)
        XCTAssertEqual(WelcomeWindow.presentation(reopening: true, defaults: relaunched), .settings)

        relaunched.set(false, forKey: SettingsKey.hideWelcomeWindow)
        XCTAssertEqual(WelcomeWindow.presentation(reopening: false, defaults: relaunched), .welcome)
        XCTAssertEqual(WelcomeWindow.presentation(reopening: true, defaults: relaunched), .welcome)
    }
}
