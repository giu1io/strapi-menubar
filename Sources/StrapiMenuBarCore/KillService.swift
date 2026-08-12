import Foundation

/// Stops a running Strapi instance.
///
/// **Why the whole tree, and why not the process group.** A Strapi instance is a
/// small tree (root CLI → forked reload child → esbuild helpers). Signalling only
/// the root leaves the child holding the TCP port, so the port stays bound and
/// the next `develop` picks a different one — exactly the confusing state this
/// app exists to make visible. The obvious fix, `killpg`, is *wrong* here: a
/// server started from a terminal shares that shell's process group, so killing
/// the group can take down the user's shell (and, under `swift run`, this very
/// app). So we signal the enumerated tree pids directly.
///
/// Order matters: children first, then the root. Killing the root first can make
/// it reap-and-respawn its child (that is what the reload supervisor does), and
/// the app then re-discovers a "surviving" instance a moment later.
enum KillService {

    /// How long to wait for a graceful exit before escalating to SIGKILL.
    static let escalationDelay: TimeInterval = 3

    /// Result of a stop attempt, for the caller to report.
    struct Outcome {
        /// Pids that were still alive after SIGTERM and had to be SIGKILLed.
        var escalated: [Int32] = []
        /// Pids still alive after SIGKILL — almost always a permissions problem.
        var survived: [Int32] = []

        var isClean: Bool { escalated.isEmpty && survived.isEmpty }
    }

    /// Terminate an instance's process tree gracefully, escalating if needed.
    ///
    /// Blocking (it waits out the escalation delay), so callers must run it off
    /// the main actor.
    static func terminate(pids: [Int32],
                          signaller: (Int32, Int32) -> Bool = sendSignal,
                          isAlive: (Int32) -> Bool = alive,
                          wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Outcome {
        var outcome = Outcome()
        // Deepest-first: the tree came back breadth-first from the root, so
        // reversing it signals helpers and the forked child before the root.
        let ordered = Array(pids.reversed())

        for pid in ordered {
            _ = signaller(pid, SIGTERM)
        }

        // Give the tree a chance to shut down cleanly (Strapi closes its server
        // and flushes on SIGTERM). Poll rather than sleeping the full delay so a
        // quick, clean exit doesn't stall the UI's "terminating" state.
        let deadline = Date().addingTimeInterval(escalationDelay)
        while Date() < deadline {
            if !ordered.contains(where: isAlive) { return outcome }
            wait(0.1)
        }

        // Anything still standing gets SIGKILL.
        for pid in ordered where isAlive(pid) {
            outcome.escalated.append(pid)
            _ = signaller(pid, SIGKILL)
        }

        // SIGKILL can't be caught, but the process still needs a moment to be
        // reaped before `kill(pid, 0)` reports it gone.
        wait(0.3)
        outcome.survived = outcome.escalated.filter(isAlive)
        return outcome
    }

    /// Send `signal` to `pid`. Returns false when the process is gone or not ours.
    static func sendSignal(_ pid: Int32, _ signal: Int32) -> Bool {
        guard pid > 1 else { return false } // never signal init or a bogus pid
        return kill(pid, signal) == 0
    }

    /// True when the pid still exists and we may signal it.
    ///
    /// `kill(pid, 0)` sets `EPERM` for a live process owned by someone else, so
    /// that counts as alive; only `ESRCH` means genuinely gone.
    static func alive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
