import Testing
import Foundation
@testable import StrapiMenuBarCore

@Suite("app settings")
struct AppSettingsTests {

    /// Each test gets its own defaults suite so persistence is exercised for real
    /// without touching the user's saved settings.
    private func freshDefaults() -> UserDefaults {
        let name = "StrapiMenuBarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("defaults are sensible on first launch")
    func firstLaunchDefaults() {
        let settings = AppSettings(defaults: freshDefaults())
        #expect(settings.folders.isEmpty)
        #expect(settings.ideCommand == "code {path}")
        #expect(settings.refreshInterval == 5)
        // Killing a dev server is destructive, so confirmation is on by default.
        #expect(settings.confirmBeforeKill)
    }

    @Test("watched folders persist across instances")
    func foldersPersist() {
        let defaults = freshDefaults()
        let first = AppSettings(defaults: defaults)
        first.addFolder(path: "/tmp/projects", depth: 3)

        let second = AppSettings(defaults: defaults)
        #expect(second.folders.count == 1)
        #expect(second.folders.first?.path == "/tmp/projects")
        #expect(second.folders.first?.depth == 3)
    }

    @Test("adding the same path twice is a no-op")
    func noDuplicates() {
        let settings = AppSettings(defaults: freshDefaults())
        settings.addFolder(path: "/tmp/a")
        settings.addFolder(path: "/tmp/a")
        #expect(settings.folders.count == 1)
    }

    @Test("blank paths are ignored")
    func ignoresBlank() {
        let settings = AppSettings(defaults: freshDefaults())
        settings.addFolder(path: "   ")
        #expect(settings.folders.isEmpty)
    }

    @Test("depth changes persist and never go negative")
    func depthUpdates() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.addFolder(path: "/tmp/a", depth: 1)
        let folder = settings.folders[0]

        settings.setDepth(4, for: folder)
        #expect(AppSettings(defaults: defaults).folders[0].depth == 4)

        settings.setDepth(-2, for: folder)
        #expect(settings.folders[0].depth == 0)
    }

    @Test("removing a folder persists")
    func remove() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.addFolder(path: "/tmp/a")
        settings.removeFolder(settings.folders[0])
        #expect(AppSettings(defaults: defaults).folders.isEmpty)
    }

    /// The toggle must persist `false` — reading it with a plain `bool(forKey:)`
    /// would make a stored `false` indistinguishable from "never set" and
    /// silently flip confirmation back on.
    @Test("a disabled kill confirmation stays disabled")
    func confirmationPersistsFalse() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.confirmBeforeKill = false
        #expect(AppSettings(defaults: defaults).confirmBeforeKill == false)
    }
}

@Suite("IDE service")
struct IDEServiceTests {

    @Test("quotes paths safely for the shell")
    func quoting() {
        #expect(IDEService.singleQuote("/a/b") == "'/a/b'")
        #expect(IDEService.singleQuote("/a/My Projects") == "'/a/My Projects'")
        // An embedded quote must not break out of the quoting.
        #expect(IDEService.singleQuote("/a/it's") == "'/a/it'\\''s'")
    }

    @Test("picks the interactive rc matching the login shell")
    func interactiveRC() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }

        // Nothing there yet — nothing to source.
        #expect(IDEService.interactiveRC(for: "/bin/zsh", home: home) == nil)

        FileManager.default.createFile(atPath: home + "/.zshrc", contents: Data())
        #expect(IDEService.interactiveRC(for: "/bin/zsh", home: home) == home + "/.zshrc")
        // A bash login shell must not pick up the zsh rc.
        #expect(IDEService.interactiveRC(for: "/bin/bash", home: home) == nil)
        #expect(IDEService.interactiveRC(for: "/usr/local/bin/fish", home: home) == nil)
    }
}

private extension FileManager {
    func createFile(atPath path: String, contents: Data) {
        createFile(atPath: path, contents: contents, attributes: nil)
    }
}
