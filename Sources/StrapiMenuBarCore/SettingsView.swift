import SwiftUI
import AppKit

/// Settings window: watched folders (with per-folder depth), IDE command,
/// refresh interval, kill confirmation and launch-at-login.
public struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: InstanceStore
    @EnvironmentObject var updater: UpdaterInterface
    @EnvironmentObject var loginItem: LoginItemService

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                foldersSection
                Divider()
                ideSection
                Divider()
                behaviourSection
                if loginItem.isAvailable {
                    Divider()
                    generalSection
                }
                if updater.isAvailable {
                    Divider()
                    updatesSection
                }
            }
            .padding(20)
        }
        .frame(width: 520, height: 560)
        // The system (or System Settings) may have changed the login-item state
        // while we were closed — re-read it whenever the window appears.
        .onAppear { loginItem.refresh() }
    }

    // MARK: Folders

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watched folders")
                .font(.headline)
            Text("Strapi instances running inside these folders show up in the menu. "
                 + "Depth controls how far below a folder an instance may run and still be listed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if settings.folders.isEmpty {
                Text("No folders yet — add the folder your projects live in, e.g. ~/projects.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(settings.folders) { folder in
                        FolderRow(folder: folder)
                        if folder.id != settings.folders.last?.id { Divider() }
                    }
                }
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                Button("Add folder…") { pickFolders() }
                Spacer()
                Button("Refresh now") { store.refresh() }
            }
        }
    }

    /// Folder picker. Allows selecting several at once, since Strapi projects
    /// usually live side by side under one parent directory.
    private func pickFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Choose folders to watch for running Strapi instances"
        if panel.runModal() == .OK {
            for url in panel.urls {
                settings.addFolder(path: url.path)
            }
        }
    }

    // MARK: IDE

    private var ideSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preferred IDE")
                .font(.headline)
            Text("Command run when you click an instance. `{path}` is replaced with the "
                 + "project folder; if you omit it, the path is appended.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("code {path}", text: $settings.ideCommand)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            Text("Examples: `code {path}` · `cursor {path}` · `idea {path}` · `open -a \"Sublime Text\" {path}`")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Behaviour

    private var behaviourSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Behaviour")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Refresh every")
                    Slider(value: $settings.refreshInterval, in: 2...60, step: 1)
                        .frame(width: 200)
                    Text("\(Int(settings.refreshInterval))s")
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 40, alignment: .leading)
                }
                Text("How often the process table is scanned. Each scan is two batched "
                     + "shell calls, so a short interval is inexpensive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Ask before stopping an instance", isOn: $settings.confirmBeforeKill)
                Text("Stopping sends SIGTERM to the instance's whole process tree "
                     + "(the CLI, its forked reload child and any build helpers), "
                     + "escalating to SIGKILL only if it doesn't exit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: General

    /// Launch-at-login, backed by `SMAppService`. Only shown for a bundled `.app`
    /// (`LoginItemService.isAvailable`); hidden under `swift run`/demo where there
    /// is no bundle to register.
    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("General").font(.headline)
            Toggle("Open at login", isOn: $loginItem.isEnabled)
            Text("Start Strapi Menu Bar automatically when you log in.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Updates

    /// Sparkle-backed auto-updates. Only shown when a real updater is wired up
    /// (the app target); hidden in the demo build. The toggle mirrors Sparkle's
    /// own `automaticallyChecksForUpdates`, and "Check now" runs a user-initiated
    /// check that always shows UI.
    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Updates").font(.headline)
            Toggle("Automatically check for updates",
                   isOn: $updater.automaticallyChecksForUpdates)
            HStack {
                Button("Check for updates now") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                Spacer()
            }
            Text("Updates are downloaded from GitHub releases and verified with a "
               + "built-in signature before installing.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One watched folder: its path, a depth stepper, and a remove button.
struct FolderRow: View {
    let folder: WatchFolder
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name)
                    .font(.body)
                    .lineLimit(1)
                Text(abbreviated)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            Spacer()

            HStack(spacing: 4) {
                Text(folder.depthLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .trailing)
                Stepper(
                    "Depth",
                    value: Binding(
                        get: { folder.depth },
                        set: { settings.setDepth($0, for: folder) }
                    ),
                    in: 0...10
                )
                .labelsHidden()
            }
            .help("How many levels below this folder to include")

            Button {
                settings.removeFolder(folder)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Stop watching this folder")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    /// Show the path with `~` for the home directory, so long paths stay legible.
    private var abbreviated: String {
        (folder.path as NSString).abbreviatingWithTildeInPath
    }
}
