import Foundation
import ServiceManagement

/// "Open at login" backed by `SMAppService.mainApp` (macOS 13+).
///
/// Unlike the other settings, the source of truth here is **the system**, not
/// `AppSettings`/UserDefaults: macOS remembers the registration across launches
/// and the user can also toggle it from System Settings › General › Login Items.
/// So this is a thin observable wrapper that reads/writes `SMAppService` directly
/// and keeps a published `isEnabled` mirror for the SwiftUI toggle to bind to.
///
/// It only functions for a real bundled, launchable `.app`: `SMAppService`
/// registers the app *bundle*, so under `swift run` or the demo build there is
/// nothing to register. `isAvailable` reflects that — false → the UI hides the
/// control (mirrors how `UpdaterInterface.isAvailable` gates the updates
/// section), so we never show a dead toggle that silently fails.
@MainActor
public final class LoginItemService: ObservableObject {
    /// Whether launch-at-login can actually be controlled here — i.e. we're a
    /// bundled `.app`. False under `swift run`/demo, where the UI hides the toggle.
    @Published public private(set) var isAvailable: Bool

    /// Mirrors `SMAppService.mainApp.status == .enabled`. Setting it registers or
    /// unregisters the login item; on failure it snaps back to the real status so
    /// the toggle never lies about what the system will actually do.
    @Published public var isEnabled: Bool {
        didSet {
            guard !suppressDidSet else { return }
            apply(isEnabled)
        }
    }

    /// Guards against `apply` firing while we're syncing `isEnabled` from status.
    private var suppressDidSet = false

    public init() {
        let available = Self.isBundledApp
        isAvailable = available
        if available {
            isEnabled = SMAppService.mainApp.status == .enabled
        } else {
            isEnabled = false
        }
    }

    /// Re-read the system status into `isEnabled` (e.g. the user changed it in
    /// System Settings while the app was open). Call when the settings window
    /// appears.
    public func refresh() {
        guard isAvailable else { return }
        let enabled = SMAppService.mainApp.status == .enabled
        if enabled != isEnabled {
            suppressDidSet = true
            isEnabled = enabled
            suppressDidSet = false
        }
    }

    private func apply(_ enabled: Bool) {
        guard isAvailable else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Registration can fail (e.g. the bundle isn't in a launchable
            // location yet). Reflect the real status back so the toggle matches
            // reality rather than the user's failed intent.
            NSLog("LoginItemService: failed to \(enabled ? "register" : "unregister"): \(error)")
            let real = SMAppService.mainApp.status == .enabled
            suppressDidSet = true
            isEnabled = real
            suppressDidSet = false
        }
    }

    /// A bundled, launchable `.app` (has a bundle id and lives in a `.app`).
    /// True only for the packaged build produced by `scripts/release.sh`.
    private static let isBundledApp: Bool = {
        Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }()
}
