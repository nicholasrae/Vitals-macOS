import AppKit
import SwiftUI

/// A deliberate reopen must still reach Settings if macOS hides the menu-bar item.
final class WelcomeWindow {
    private var window: NSWindow?

    // Reopening should bring the window to the current Space, including a full-screen app.
    static let collectionBehavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    /// macOS marks the open event when it starts a login item. The event is only
    /// available while the app finishes launching.
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    enum Presentation { case welcome, settings, none }

    static func presentation(reopening: Bool, defaults: UserDefaults = .standard) -> Presentation {
        guard defaults.bool(forKey: SettingsKey.hideWelcomeWindow) else { return .welcome }
        return reopening ? .settings : .none
    }

    func show(reopening: Bool = false) {
        switch Self.presentation(reopening: reopening) {
        case .none:
            return
        case .settings:
            window?.close()
            Self.openSettings()
        case .welcome:
            showWelcomeWindow()
        }
    }

    private func showWelcomeWindow() {
        let window = self.window ?? makeWindow()
        self.window = window
        window.collectionBehavior = Self.collectionBehavior
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // An app without a Dock icon isn't always allowed to come forward by itself.
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let view = WelcomeView(openSettings: Self.openSettings) { [weak self] in self?.window?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable]
        window.title = AppIdentity.name
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    /// SwiftUI's `openSettings` only works inside a scene, so run the Settings command in
    /// the app's main menu. Its title is fixed, but its shortcut can be changed by the user.
    private static func openSettings() {
        NSApp.activate()
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.title == SettingsCommand.title }) else { return }
        menu.performActionForItem(at: index)
    }
}

/// Replaces SwiftUI's own Settings command so that the welcome window knows its title.
struct SettingsCommand: View {
    static let title = "Settings…"
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(Self.title) { openSettings() }
            .keyboardShortcut(",")
    }
}

struct WelcomeView: View {
    @AppStorage(SettingsKey.hideWelcomeWindow) private var hideWelcomeWindow = false
    var openSettings: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(AppIdentity.name) is running")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Look for its live readings in the menu bar. There is no Dock icon.")
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Can’t see it?").font(.headline)
                Text("If the menu bar is full, quit another menu bar app to make room. You can always reopen \(AppIdentity.name) to reach Settings.")
                    .foregroundStyle(.secondary)
            }
            Toggle("Don’t show again", isOn: $hideWelcomeWindow)
                .toggleStyle(.checkbox)
                .help("You can turn this window back on in Settings → General.")
            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                    .accessibilityLabel("Quit \(AppIdentity.name)")
                Spacer()
                Button("Settings…", action: openSettings)
                Button("OK", action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
    }
}
