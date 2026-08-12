import Foundation

/// Result of running an external command.
struct ShellResult {
    let status: Int32
    let stdout: String
    let stderr: String

    var ok: Bool { status == 0 }
    var trimmedOut: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Runs external commands (ps, lsof, kill, the IDE launcher).
///
/// GUI apps on macOS launch with a very small PATH, so we build an augmented
/// PATH that includes the usual Homebrew and system locations. That is what
/// makes the tools resolvable when the app is double-clicked from Finder
/// instead of started from a login shell.
enum Shell {
    /// PATH used for every command. Homebrew (Apple Silicon + Intel) first,
    /// then the standard system directories.
    static let augmentedPath: String = {
        let extras = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existing = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return (extras + [existing]).joined(separator: ":")
    }()

    /// Runs `tool args...` (tool resolved through PATH via /usr/bin/env).
    @discardableResult
    static func run(_ tool: String,
                    _ args: [String],
                    cwd: String? = nil,
                    timeout: TimeInterval = 20) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [tool] + args

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = augmentedPath
        process.environment = env

        if let cwd, !cwd.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Give every command a closed stdin (/dev/null) rather than letting it
        // inherit the app's. A GUI app launched from Finder has no controlling
        // tty, and a subprocess that reads stdin would otherwise block on the
        // missing terminal until the watchdog kills it. Our tools never read
        // stdin, so a null stdin is always safe.
        process.standardInput = FileHandle.nullDevice

        // Drain both pipes concurrently on background queues. If we instead
        // waited for the process to exit before reading, a command that writes
        // more than the ~64KB OS pipe buffer (`ps -A` with long node command
        // lines blows straight past it) would block on write while we block on
        // wait — a deadlock the watchdog then papers over by killing the
        // process, losing its output.
        var outData = Data()
        var errData = Data()
        let drainGroup = DispatchGroup()
        func drain(_ pipe: Pipe, into sink: @escaping (Data) -> Void) {
            drainGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                sink(data)
                drainGroup.leave()
            }
        }
        let syncQueue = DispatchQueue(label: "Shell.output")
        drain(outPipe) { d in syncQueue.sync { outData = d } }
        drain(errPipe) { d in syncQueue.sync { errData = d } }

        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: "launch failed: \(error)")
        }

        // Simple watchdog so a hung command can't freeze the UI refresh.
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(20_000) // 20ms
        }
        if process.isRunning {
            process.terminate()
        }

        process.waitUntilExit()
        // Reads finish once the pipe write-ends close (on process exit/termination).
        drainGroup.wait()

        return ShellResult(
            status: process.terminationStatus,
            stdout: syncQueue.sync { String(data: outData, encoding: .utf8) ?? "" },
            stderr: syncQueue.sync { String(data: errData, encoding: .utf8) ?? "" }
        )
    }
}
