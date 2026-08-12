import SwiftUI
import AppKit

/// The panel shown when clicking the menu bar icon.
public struct MenuContentView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: InstanceStore
    @EnvironmentObject var updater: UpdaterInterface
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            if settings.folders.isEmpty {
                emptyState(
                    icon: "folder.badge.questionmark",
                    title: "No folders configured",
                    detail: "Add the folders where your Strapi projects live to see running instances."
                )
            } else if store.instances.isEmpty {
                emptyState(
                    icon: "moon.zzz",
                    title: "No Strapi instances running",
                    detail: "Nothing is running under your watched folders. Start one with `strapi develop`."
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.instances) { instance in
                            InstanceRow(instance: instance)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 420)
            }

            if let error = store.lastError {
                Divider()
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }

            Divider()
            footer
        }
        .frame(width: 400)
    }

    private var header: some View {
        HStack {
            Text("Strapi Instances")
                .font(.headline)
            if !store.instances.isEmpty {
                Text("\(store.instances.count)")
                    .font(.caption2).bold()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.accentColor)
                    .clipShape(Capsule())
            }
            Spacer()
            if store.isRefreshing {
                ProgressView().controlSize(.small)
            }
            Button {
                store.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh now")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.subheadline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if settings.folders.isEmpty {
                Button("Open Settings") { showSettings() }
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    private var footer: some View {
        HStack {
            if let last = store.lastRefresh {
                Text("Updated \(last.formatted(date: .omitted, time: .standard))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .buttonStyle(.borderless)
                    .disabled(!updater.canCheckForUpdates)
            }
            Button("Settings") { showSettings() }
                .buttonStyle(.borderless)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func showSettings() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "settings")
    }
}

/// A single instance row: name + port + metrics, open-in-IDE (row click),
/// open-admin and stop buttons.
struct InstanceRow: View {
    let instance: StrapiInstance
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: InstanceStore
    @State private var hovering = false
    @State private var confirmingKill = false

    var body: some View {
        HStack(spacing: 8) {
            statusIcon
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(instance.name)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                    if let port = instance.port {
                        Text(":\(String(port))")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    kindBadge
                }
                Text(metricsLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if instance.adminURL != nil {
                Button {
                    store.openAdmin(instance)
                } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(.borderless)
                .help("Open the admin panel in your browser")
            }

            Button {
                if settings.confirmBeforeKill {
                    confirmingKill = true
                } else {
                    store.stop(instance)
                }
            } label: {
                Image(systemName: instance.isTerminating ? "hourglass" : "stop.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(instance.isTerminating ? Color.secondary : Color.red)
            .disabled(instance.isTerminating)
            .help(instance.isTerminating ? "Stopping…" : "Stop this instance")
            .confirmationDialog(
                "Stop \(instance.name)?",
                isPresented: $confirmingKill,
                titleVisibility: .visible
            ) {
                Button("Stop Instance", role: .destructive) { store.stop(instance) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmationMessage)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            store.open(instance)
        }
        .help("Open \(instance.projectRoot) in your IDE")
    }

    /// The caption under the name: the location plus whatever metrics resolved.
    /// Built by joining only the parts we actually have, so a missing port or an
    /// unreadable CPU reading leaves no stray separators behind.
    private var metricsLine: String {
        var parts: [String] = [instance.subtitle]
        if let uptime = instance.uptimeLabel { parts.append("up \(uptime)") }
        if let cpu = instance.cpuLabel { parts.append("\(cpu) CPU") }
        if let memory = instance.memoryLabel { parts.append(memory) }
        return parts.joined(separator: " · ")
    }

    private var confirmationMessage: String {
        let where_ = instance.port.map { "on port \($0)" } ?? "with no detected port"
        return "This stops the \(instance.command.label) server \(where_) "
            + "and its \(instance.pids.count) process(es). Unsaved work in the running app may be lost."
    }

    private var kindBadge: some View {
        Text(instance.kind.badgeText)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.secondary.opacity(0.15))
            .clipShape(Capsule())
            .help(instance.kind.helpText)
    }

    private var rowBackground: Color {
        if instance.isTerminating { return Color.red.opacity(0.08) }
        if hovering { return Color.accentColor.opacity(0.12) }
        return Color.clear
    }

    @ViewBuilder
    private var statusIcon: some View {
        if instance.isTerminating {
            Image(systemName: "hourglass")
                .foregroundStyle(.secondary)
                .help("Stopping…")
        } else {
            Image(systemName: "cylinder.fill")
                .foregroundStyle(.green)
                .help("\(instance.command.label) — running (pid \(instance.pid))")
        }
    }
}
