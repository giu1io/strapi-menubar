import Foundation
import Combine
import Sparkle
import StrapiMenuBarCore

/// Owns Sparkle's updater and feeds a Core `UpdaterInterface` that the SwiftUI
/// views bind to.
///
/// Sparkle drives everything from `SPUStandardUpdaterController`: it reads the
/// appcast at `SUFeedURL` (set in Info.plist), verifies each update's EdDSA
/// signature against `SUPublicEDKey`, and shows the standard update UI. Core —
/// and therefore the test/demo builds — must not link Sparkle, so this app-only
/// class keeps the framework on one side of the module boundary and exposes the
/// plain `UpdaterInterface` (Combine only) on the other.
///
/// `startingUpdater: true` starts the scheduled background checker immediately;
/// with `automaticallyChecksForUpdates` on (the default), Sparkle polls the feed
/// on its own cadence and notifies the user when a newer *signed* build is
/// available. Under `swift run` the binary is unsigned/unbundled and no update
/// applies, but the controller is harmless there — it simply never finds one.
@MainActor
final class UpdaterController {
    /// The dependency-free observable the views see. Injected into the SwiftUI
    /// environment by the app.
    let interface = UpdaterInterface(isAvailable: true)

    private let controller: SPUStandardUpdaterController
    private var cancellables = Set<AnyCancellable>()

    private var updater: SPUUpdater { controller.updater }

    init() {
        // No custom delegates: the default user driver shows Sparkle's standard
        // update sheet, which is exactly what we want.
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )

        // Seed the interface from Sparkle's persisted state, then wire the
        // callbacks so UI actions reach the real updater.
        interface.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        interface.onCheckForUpdates = { [weak self] in
            self?.updater.checkForUpdates()
        }
        interface.onToggleAutomatic = { [weak self] enabled in
            self?.updater.automaticallyChecksForUpdates = enabled
        }

        // Keep `canCheckForUpdates` in sync so the menu item / button disables
        // itself while a check or install is already in flight.
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] can in
                self?.interface.canCheckForUpdates = can
            }
            .store(in: &cancellables)
    }
}
