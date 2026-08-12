import Foundation
import Combine

/// User-configurable settings, persisted in UserDefaults.
///
/// - `folders`: folders to watch for running Strapi instances, each with its own
///   recursion depth.
/// - `ideCommand`: command template used to open a project. `{path}` is replaced
///   with the project path. Examples:
///     code {path}
///     cursor {path}
///     idea {path}
///     open -a "Sublime Text" {path}
///   If no `{path}` placeholder is present, the path is appended as the last
///   argument.
/// - `refreshInterval`: seconds between process scans.
/// - `confirmBeforeKill`: ask before stopping an instance.
public final class AppSettings: ObservableObject {
    @Published public var folders: [WatchFolder] {
        didSet { persistFolders() }
    }
    @Published var ideCommand: String {
        didSet { defaults.set(ideCommand, forKey: Keys.ide) }
    }
    @Published var refreshInterval: Double {
        didSet { defaults.set(refreshInterval, forKey: Keys.refresh) }
    }
    @Published var confirmBeforeKill: Bool {
        didSet { defaults.set(confirmBeforeKill, forKey: Keys.confirmKill) }
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let folders = "folders.json"
        static let ide = "ideCommand"
        static let refresh = "refreshInterval"
        static let confirmKill = "confirmBeforeKill"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let data = defaults.data(forKey: Keys.folders),
           let decoded = try? JSONDecoder().decode([WatchFolder].self, from: data) {
            folders = decoded
        } else {
            folders = []
        }
        ideCommand = defaults.string(forKey: Keys.ide) ?? "code {path}"
        // Process scanning is cheap (two batched shell calls), and a dev server
        // starting or stopping is something you want reflected promptly, so the
        // default cadence is deliberately short.
        let stored = defaults.double(forKey: Keys.refresh)
        refreshInterval = stored > 0 ? stored : 5
        // Default to confirming: a dev server can hold unsaved state, and an
        // accidental click shouldn't discard it.
        confirmBeforeKill = defaults.object(forKey: Keys.confirmKill) as? Bool ?? true
    }

    private func persistFolders() {
        if let data = try? JSONEncoder().encode(folders) {
            defaults.set(data, forKey: Keys.folders)
        }
    }

    /// Add a folder to watch. Ignores duplicates by path.
    func addFolder(path: String, depth: Int = 2) {
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        guard !folders.contains(where: { $0.path == clean }) else { return }
        folders.append(WatchFolder(path: clean, depth: depth))
    }

    func removeFolder(_ folder: WatchFolder) {
        folders.removeAll { $0.id == folder.id }
    }

    func setDepth(_ depth: Int, for folder: WatchFolder) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index].depth = max(0, depth)
    }
}
