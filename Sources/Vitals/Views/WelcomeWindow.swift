import AppKit
import SwiftUI

/// Shown on first launch and whenever the app is opened again. macOS can hide a
/// menu-bar item when space runs out, and this is then the only way to reach
/// Settings and Quit.
final class WelcomeWindow {
    private var window: NSWindow?

    func showOnFirstLaunch() {
        guard !UserDefaults.standard.bool(forKey: SettingsKey.hasShownWelcome) else { return }
        show()
    }

    func show() {
        UserDefaults.standard.set(true, forKey: SettingsKey.hasShownWelcome)
        let window = self.window ?? makeWindow()
        self.window = window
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
        // Opening the app again brings the window to the Space in use.
        window.collectionBehavior = .moveToActiveSpace
        window.center()
        return window
    }

    /// SwiftUI's `openSettings` only works inside a scene, so use the Settings command
    /// that SwiftUI adds to the app's main menu.
    private static func openSettings() {
        NSApp.activate()
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return }
        menu.performActionForItem(at: index)
    }
}

struct WelcomeView: View {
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
                Text("macOS hides items when the menu bar is full, often beside the notch. Quit another menu bar app to make room. Open \(AppIdentity.name) again whenever you need this window.")
                    .foregroundStyle(.secondary)
            }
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
