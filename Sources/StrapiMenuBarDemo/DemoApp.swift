import SwiftUI
import AppKit
import StrapiMenuBarCore

/// Boots the real UI with fixed sample data — no process scanning — so
/// screenshots are reproducible. Run with `swift run StrapiMenuBarDemo`.
@main
struct StrapiMenuBarDemoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettings
    @StateObject private var store: InstanceStore
    // The demo has no real updater; the base interface reports unavailable so
    // MenuContentView/SettingsView hide the updates controls.
    @StateObject private var updater = UpdaterInterface()
    // The demo isn't a bundled `.app`, so this reports unavailable and the
    // Settings "Open at login" toggle hides itself.
    @StateObject private var loginItem = LoginItemService()

    init() {
        // A throwaway defaults domain so the demo can seed watched folders
        // without touching the real app's saved settings.
        let demoDefaults = UserDefaults(suiteName: "StrapiMenuBarDemo") ?? .standard
        let s = AppSettings(defaults: demoDefaults)
        s.folders = DemoData.folders
        _settings = StateObject(wrappedValue: s)
        _store = StateObject(wrappedValue: InstanceStore(settings: s, demoInstances: DemoData.instances))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(updater)
        } label: {
            Image(systemName: "cylinder.fill")
        }
        .menuBarExtraStyle(.window)

        Window("Strapi Menu Bar — Settings", id: "settings") {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(updater)
                .environmentObject(loginItem)
        }
        .windowResizability(.contentSize)
    }
}

/// Fixed sample data covering the interesting row variations: a monorepo run from
/// a subfolder, a generated app on a non-default port, and one mid-shutdown.
enum DemoData {
    static let folders: [WatchFolder] = [
        WatchFolder(path: "/Users/you/projects", depth: 2),
        WatchFolder(path: "/Users/you/test-projects", depth: 3)
    ]

    static let instances: [StrapiInstance] = [
        StrapiInstance(
            pid: 71128,
            cwd: "/Users/you/projects/strapi/examples/getstarted",
            projectRoot: "/Users/you/projects/strapi",
            port: 1337,
            pids: [71128, 71140, 71179],
            kind: .monorepo,
            command: .develop,
            uptime: 4_920,
            cpuPercent: 12.4,
            memoryBytes: 512 * 1_048_576
        ),
        StrapiInstance(
            pid: 12056,
            cwd: "/Users/you/test-projects/strapi-releases/5.52.0/app-yarn",
            projectRoot: "/Users/you/test-projects/strapi-releases/5.52.0/app-yarn",
            port: 1360,
            pids: [12056, 12115],
            kind: .app,
            command: .develop,
            uptime: 56_160,
            cpuPercent: 0.6,
            memoryBytes: 184 * 1_048_576
        ),
        StrapiInstance(
            pid: 33001,
            cwd: "/Users/you/test-projects/demo-shop",
            projectRoot: "/Users/you/test-projects/demo-shop",
            port: 1341,
            pids: [33001, 33002],
            kind: .app,
            command: .start,
            uptime: 305,
            cpuPercent: 2.1,
            memoryBytes: 210 * 1_048_576,
            isTerminating: true
        )
    ]
}
