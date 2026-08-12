import AppKit

/// Keeps the app out of the Dock (menu-bar-only). Shared by the real app and the
/// demo/screenshot build.
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
