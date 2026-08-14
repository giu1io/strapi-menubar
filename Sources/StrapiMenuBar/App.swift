import SwiftUI
import AppKit
import StrapiMenuBarCore

@main
struct StrapiMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettings
    @StateObject private var store: InstanceStore
    @StateObject private var updaterInterface: UpdaterInterface
    // Launch-at-login. Only the Settings window binds to it (nothing in the panel
    // exposes the toggle), and it reports unavailable unless we're a bundled `.app`.
    @StateObject private var loginItem = LoginItemService()
    // Held for the app's lifetime: it owns the Sparkle controller and feeds
    // `updaterInterface`. Kept off SwiftUI's `@StateObject` because it isn't an
    // ObservableObject — the views bind to its `interface` instead.
    private let updater: UpdaterController

    init() {
        let s = AppSettings()
        _settings = StateObject(wrappedValue: s)
        _store = StateObject(wrappedValue: InstanceStore(settings: s))
        let up = UpdaterController()
        updater = up
        _updaterInterface = StateObject(wrappedValue: up.interface)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(updaterInterface)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("Strapi Menu Bar — Settings", id: "settings") {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(updaterInterface)
                .environmentObject(loginItem)
        }
        .windowResizability(.contentSize)
    }

    /// Filled server cylinder when something is running, hollow when nothing is.
    /// Deliberately *not* `bolt.horizontal.circle.fill`: another menu bar app on
    /// this machine already uses that glyph for its own active state, and two
    /// identical icons side by side in the menu bar are indistinguishable.
    private var menuBarSymbol: String {
        store.hasRunningInstances ? "cylinder.fill" : "cylinder"
    }
}
