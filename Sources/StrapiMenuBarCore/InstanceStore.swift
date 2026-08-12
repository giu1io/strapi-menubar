import Foundation
import Combine

/// Owns the live list of running Strapi instances shown in the menu.
///
/// A single refresh cadence is enough: everything on a row (existence, port,
/// CPU, uptime) comes from the same two batched shell calls, so there's nothing
/// that would benefit from being polled at a different rate. Don't add a second
/// timer without a data source that actually warrants one.
@MainActor
public final class InstanceStore: ObservableObject {
    @Published public private(set) var instances: [StrapiInstance] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    /// Set when a stop attempt couldn't fully kill a tree, so the UI can say so.
    @Published var lastError: String?

    private let settings: AppSettings
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isScanning = false
    /// Carries the previous scan's CPU counters so live load can be derived.
    /// Lives on the store rather than inside the service because it is state
    /// spanning scans, and the store is what owns the scan cadence.
    private var cpuSampler = CPUSampler()

    /// Pids the user has asked to stop, kept here rather than only on the row so
    /// the "stopping…" state survives the refreshes that happen while the tree
    /// winds down. Cleared when the instance actually disappears.
    private var terminating: Set<Int32> = []

    /// True when any instance is currently running — drives the menu bar glyph.
    public var hasRunningInstances: Bool { !instances.isEmpty }

    /// Seed a store with fixed content and no live scanning — used by the
    /// `StrapiMenuBarDemo` target to boot the real UI with sample data for
    /// screenshots. No timer is started and no process scanning runs.
    public init(settings: AppSettings, demoInstances: [StrapiInstance]) {
        self.settings = settings
        self.instances = demoInstances
        self.lastRefresh = Date()
    }

    public init(settings: AppSettings) {
        self.settings = settings

        // Re-scan whenever the watched folders change.
        settings.$folders
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            .store(in: &cancellables)

        settings.$refreshInterval
            .sink { [weak self] interval in
                Task { @MainActor in self?.startTimer(interval: interval) }
            }
            .store(in: &cancellables)

        refresh()
    }

    private func startTimer(interval: Double) {
        timer?.invalidate()
        let clamped = max(2, interval)
        timer = Timer.scheduledTimer(withTimeInterval: clamped, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Re-scan the process table and publish the result.
    func refresh() {
        guard !isScanning else { return }
        isScanning = true
        isRefreshing = true
        let folders = settings.folders

        Task.detached(priority: .userInitiated) {
            // The shelling-out happens here, off the main actor. The CPU sampler
            // is main-actor state (it must not be mutated concurrently), so the
            // raw rows come back first and the delta is computed on the hop.
            let rows = StrapiProcessService.processRows()
            let ports = StrapiProcessService.listeningPorts()
            let load = await MainActor.run { self.cpuSampler.sample(rows: rows) }
            let found = StrapiProcessService.instances(
                from: rows, ports: ports, folders: folders, cpuLoad: load
            )
            await MainActor.run {
                self.merge(found)
                self.lastRefresh = Date()
                self.isScanning = false
                self.isRefreshing = false
            }
        }
    }

    /// Publish a freshly-scanned list, re-stamping the pending "stopping…" state.
    private func merge(_ incoming: [StrapiInstance]) {
        // Drop stale terminating marks: once an instance is gone from the scan,
        // the kill succeeded and there's nothing left to show as stopping.
        let livePids = Set(incoming.map(\.pid))
        terminating.formIntersection(livePids)

        var merged = incoming
        for index in merged.indices where terminating.contains(merged[index].pid) {
            merged[index].isTerminating = true
        }
        instances = merged
    }

    /// Open an instance's project root in the configured IDE.
    func open(_ instance: StrapiInstance) {
        IDEService.open(path: instance.projectRoot, template: settings.ideCommand)
    }

    /// Open an instance's admin panel in the default browser.
    func openAdmin(_ instance: StrapiInstance) {
        guard let url = instance.adminURL else { return }
        IDEService.openURL(url)
    }

    /// Stop an instance: SIGTERM its tree, escalating to SIGKILL if it survives.
    ///
    /// Marks the row as stopping immediately so the UI reacts to the click even
    /// though the kill itself runs off the main actor.
    func stop(_ instance: StrapiInstance) {
        guard !instance.isTerminating else { return }
        terminating.insert(instance.pid)
        if let index = instances.firstIndex(where: { $0.pid == instance.pid }) {
            instances[index].isTerminating = true
        }
        lastError = nil
        let pids = instance.pids
        let name = instance.name

        Task.detached(priority: .userInitiated) {
            let outcome = KillService.terminate(pids: pids)
            await MainActor.run {
                if !outcome.survived.isEmpty {
                    // Surviving SIGKILL essentially only happens when the process
                    // isn't ours to signal, so say something actionable.
                    self.lastError = "Couldn't stop \(name) — \(outcome.survived.count) process(es) survived."
                    self.terminating.remove(instance.pid)
                }
                // Re-scan straight away so the row disappears without waiting
                // out the poll interval.
                self.refresh()
            }
        }
    }
}
