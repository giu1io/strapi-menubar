import Testing
import Foundation
@testable import StrapiMenuBarCore

/// The kill path is driven through its injected signaller/liveness hooks, so the
/// ordering and escalation rules are tested without signalling real processes.
@Suite("kill service")
struct KillServiceTests {

    /// Records signals and models processes dying when they receive one.
    final class FakeTree {
        var sent: [(pid: Int32, signal: Int32)] = []
        var alivePids: Set<Int32>
        /// Pids that ignore SIGTERM, to exercise escalation.
        var ignoresTerm: Set<Int32>

        init(alive: Set<Int32>, ignoresTerm: Set<Int32> = []) {
            self.alivePids = alive
            self.ignoresTerm = ignoresTerm
        }

        func signal(_ pid: Int32, _ sig: Int32) -> Bool {
            sent.append((pid, sig))
            guard alivePids.contains(pid) else { return false }
            if sig == SIGKILL || !ignoresTerm.contains(pid) {
                alivePids.remove(pid)
            }
            return true
        }

        func isAlive(_ pid: Int32) -> Bool { alivePids.contains(pid) }
    }

    /// Children must be signalled before the root: killing the root first lets
    /// the reload supervisor reap and respawn its child, so the instance appears
    /// to survive the stop.
    @Test("signals the tree deepest-first")
    func deepestFirst() {
        let tree = FakeTree(alive: [100, 200, 300])
        _ = KillService.terminate(
            pids: [100, 200, 300],
            signaller: tree.signal,
            isAlive: tree.isAlive,
            wait: { _ in }
        )
        #expect(tree.sent.map(\.pid) == [300, 200, 100])
        #expect(tree.sent.allSatisfy { $0.signal == SIGTERM })
    }

    @Test("a clean SIGTERM exit does not escalate")
    func cleanExit() {
        let tree = FakeTree(alive: [100, 200])
        let outcome = KillService.terminate(
            pids: [100, 200], signaller: tree.signal, isAlive: tree.isAlive, wait: { _ in }
        )
        #expect(outcome.isClean)
        #expect(!tree.sent.contains { $0.signal == SIGKILL })
    }

    @Test("a process ignoring SIGTERM is escalated to SIGKILL")
    func escalates() {
        let tree = FakeTree(alive: [100, 200], ignoresTerm: [200])
        let outcome = KillService.terminate(
            pids: [100, 200], signaller: tree.signal, isAlive: tree.isAlive, wait: { _ in }
        )
        #expect(outcome.escalated == [200])
        #expect(outcome.survived.isEmpty)
        #expect(tree.sent.contains { $0.pid == 200 && $0.signal == SIGKILL })
    }

    /// Surviving SIGKILL means the process wasn't ours to signal — the caller
/// turns this into a visible error rather than pretending the stop worked.
    @Test("a process surviving SIGKILL is reported")
    func survives() {
        let tree = FakeTree(alive: [100], ignoresTerm: [100])
        // Never dies, even on SIGKILL.
        let outcome = KillService.terminate(
            pids: [100],
            signaller: { pid, sig in tree.sent.append((pid, sig)); return true },
            isAlive: { _ in true },
            wait: { _ in }
        )
        #expect(outcome.escalated == [100])
        #expect(outcome.survived == [100])
    }

    /// A guard against a bad pid taking down something important: pid 1 is
    /// launchd, and 0 means "every process in the group" to `kill(2)`.
    @Test("refuses to signal pid 0 or 1")
    func refusesUnsafePids() {
        #expect(!KillService.sendSignal(0, SIGTERM))
        #expect(!KillService.sendSignal(1, SIGTERM))
        #expect(!KillService.alive(0))
        #expect(!KillService.alive(1))
    }

    @Test("the current process reads as alive, a bogus pid does not")
    func liveness() {
        #expect(KillService.alive(ProcessInfo.processInfo.processIdentifier))
        // Above the pid ceiling, so it cannot exist.
        #expect(!KillService.alive(2_000_000_000))
    }
}
