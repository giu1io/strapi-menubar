import Foundation
import Combine

/// The updater surface the UI (in this Core library) is allowed to see.
///
/// The real updater is Sparkle, which lives in the app target so that Core — and
/// therefore the test and demo builds — never links the framework. Core can't
/// reference Sparkle types, so the app injects this small, dependency-free
/// observable into the environment and wires its callbacks to the real
/// `SPUStandardUpdater`. `MenuContentView`/`SettingsView` bind to *this*.
///
/// It's a plain `ObservableObject` (not a protocol) because SwiftUI's
/// `@EnvironmentObject` needs a concrete type. The demo build injects the base
/// class as-is, where `checkForUpdates` is a no-op and updates are unavailable.
@MainActor
public class UpdaterInterface: ObservableObject {
    /// Whether an update backend is actually wired up. False in the demo build
    /// (and would be pointless under `swift run`), so the UI can hide the
    /// updates controls entirely rather than show dead buttons.
    @Published public private(set) var isAvailable: Bool

    /// Whether a check can start right now — false while one is already running,
    /// so the menu item / button can disable itself.
    @Published public var canCheckForUpdates: Bool

    /// Mirrors Sparkle's `automaticallyChecksForUpdates`. The app wires
    /// `onToggleAutomatic` to push changes into the real updater.
    @Published public var automaticallyChecksForUpdates: Bool {
        didSet { onToggleAutomatic?(automaticallyChecksForUpdates) }
    }

    /// Set by the app target to trigger a user-initiated check.
    public var onCheckForUpdates: (() -> Void)?
    /// Set by the app target to push the automatic-checks preference through.
    public var onToggleAutomatic: ((Bool) -> Void)?

    public init(
        isAvailable: Bool = false,
        automaticallyChecksForUpdates: Bool = true,
        canCheckForUpdates: Bool = true
    ) {
        self.isAvailable = isAvailable
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.canCheckForUpdates = canCheckForUpdates
    }

    /// Trigger a user-initiated "Check for Updates…". No-op when unavailable.
    public func checkForUpdates() {
        onCheckForUpdates?()
    }
}
