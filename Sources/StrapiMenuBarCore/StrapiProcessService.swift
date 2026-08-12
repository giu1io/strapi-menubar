import Foundation

/// A single row of `ps` output, parsed.
struct ProcessRow: Hashable {
    let pid: Int32
    let ppid: Int32
    let etimeSeconds: TimeInterval?
    /// Cumulative CPU seconds consumed since the process started (`ps time=`).
    /// Differences between scans give live CPU load; see `CPUSampler`.
    let cpuSeconds: TimeInterval
    /// Resident set size in bytes (`ps` reports KB; converted on parse).
    let rssBytes: UInt64
    let command: String
}

/// Turns the cumulative CPU counter `ps` reports into a live percentage.
///
/// **Why not just use `ps -o pcpu`.** That column is a *lifetime average* over
/// the whole life of the process, so a dev server that has been up for hours
/// reads ~0% no matter what it is doing right now — measured on a real instance,
/// ten concurrent admin requests moved it from 0.0% to 0.1%. As the headline
/// "is this instance busy" number it would be actively misleading. The
/// cumulative CPU *time* is monotonic, so the delta between two scans divided by
/// the wall-clock gap between them is genuine instantaneous load, and it needs no
/// extra sampling call — the same `ps` invocation already carries it.
struct CPUSampler {
    private var previous: [Int32: TimeInterval] = [:]
    private var previousAt: Date?

    /// Feed a fresh scan; returns pid → CPU% since the previous scan.
    ///
    /// The first scan has no baseline and so yields nothing rather than a
    /// fabricated figure — one poll interval later the rows show real numbers.
    mutating func sample(rows: [ProcessRow], now: Date = Date()) -> [Int32: Double] {
        var percentages: [Int32: Double] = [:]
        let current = Dictionary(rows.map { ($0.pid, $0.cpuSeconds) }, uniquingKeysWith: { a, _ in a })

        if let previousAt {
            let elapsed = now.timeIntervalSince(previousAt)
            // A zero or backwards gap (clock change, double scan in the same
            // instant) would divide by ~0 and produce a nonsense spike.
            if elapsed > 0.05 {
                for (pid, cpu) in current {
                    guard let before = previous[pid] else { continue }
                    // A pid recycled onto a different process can make the
                    // counter go backwards; report nothing rather than a
                    // negative load.
                    let delta = cpu - before
                    guard delta >= 0 else { continue }
                    percentages[pid] = (delta / elapsed) * 100
                }
            }
        }

        previous = current
        previousAt = now
        return percentages
    }
}

/// Discovers running Strapi instances by inspecting the process table.
///
/// **Why process scanning is the right call here.** Reading a tool's own on-disk
/// session state would be strictly better than sampling `ps`, but Strapi writes
/// no such registry — a dev server's existence *is* a process — so the process
/// table is the ground truth rather than a heuristic stand-in for one. What we avoid is
/// the expensive part: everything comes from **one** `ps -A` call and **one**
/// `lsof` call per refresh, with no per-process shelling out and no CPU
/// sampling loop.
///
/// The shape of a running instance matters. Strapi's CLI forks a child so it can
/// reload on file changes, so one logical instance spans several processes:
///
///     yarn develop                       ← launcher (not always present)
///      └─ strapi.js develop              ← root: holds the port
///          └─ strapi.js develop          ← forked child: does the work
///              └─ esbuild --service=…    ← build helpers
///
/// We therefore collapse each tree to its **root** Strapi process (one row per
/// instance, not four), and attribute the port and the summed CPU/memory of the
/// whole tree to it.
enum StrapiProcessService {

    /// Fields pulled from `ps`, in this order. `command=` must stay last: it
    /// contains spaces, so the parser splits the leading fields and treats the
    /// remainder as the command. `time=` (cumulative CPU) rather than `pcpu=`,
    /// because only the former can be turned into live load — see `CPUSampler`.
    private static let psFormat = "pid=,ppid=,etime=,time=,rss=,command="

    // MARK: Public entry point

    /// Scan the process table and return one instance per running Strapi tree,
    /// filtered to the configured watch folders.
    ///
    /// `cpu` carries the CPU sampler's state across scans; pass the same one each
    /// time so live load can be derived from consecutive readings.
    ///
    /// Passing an empty `folders` array returns **no** instances rather than all
    /// of them: the UI treats "no folders configured" as an explicit empty state
    /// that prompts the user to add one, and silently listing every instance on
    /// the machine would contradict the folder-scoping the user asked for.
    static func instances(folders: [WatchFolder], cpu: inout CPUSampler) -> [StrapiInstance] {
        guard !folders.isEmpty else { return [] }
        let rows = processRows()
        let ports = listeningPorts()
        let load = cpu.sample(rows: rows)
        return instances(from: rows, ports: ports, folders: folders, cpuLoad: load)
    }

    /// The pure core, split out so tests can drive it with fixture rows instead
    /// of whatever happens to be running on the machine.
    static func instances(from rows: [ProcessRow],
                          ports: [Int32: Int],
                          folders: [WatchFolder],
                          cpuLoad: [Int32: Double] = [:],
                          cwdResolver: ([Int32]) -> [Int32: String] = workingDirectories) -> [StrapiInstance] {
        let byPid = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var children: [Int32: [Int32]] = [:]
        for row in rows {
            children[row.ppid, default: []].append(row.pid)
        }

        // Every process that looks like a Strapi CLI invocation.
        let strapiPids = Set(rows.filter { classify($0.command) != nil }.map(\.pid))

        // Keep only the roots: a Strapi process whose parent is *also* Strapi is
        // the forked reload child, and belongs to its parent's row rather than
        // getting one of its own.
        let roots = strapiPids.filter { pid in
            guard let parent = byPid[pid]?.ppid else { return true }
            return !strapiPids.contains(parent)
        }

        // Resolve cwd for all roots in one batch — this is the only per-instance
        // system call, and it's the value the folder filter needs.
        let cwds = cwdResolver(Array(roots).sorted())

        var result: [StrapiInstance] = []
        for root in roots.sorted() {
            guard let row = byPid[root] else { continue }
            guard let cwd = cwds[root] else { continue }
            guard matches(cwd: cwd, folders: folders) else { continue }

            let tree = descendants(of: root, children: children)
            let (kind, command) = classify(row.command) ?? (.app, .other)

            // The port can be held by the root or by the forked child, so check
            // the whole tree. Prefer the lowest pid's port (the root's, when it
            // has one) for stability across reloads.
            let port = tree.compactMap { ports[$0] }.first

            // CPU and memory are summed across the tree: the forked child does
            // the real work, so the root's own numbers alone would read ~0% and
            // badly understate a busy instance. CPU stays nil until the sampler
            // has two readings to compare, so the row shows nothing rather than
            // a misleading 0% on the first scan.
            let treeLoad = tree.compactMap { cpuLoad[$0] }
            let cpu = treeLoad.isEmpty ? nil : treeLoad.reduce(0, +)
            let memory = tree.compactMap { byPid[$0]?.rssBytes }.reduce(0, +)

            result.append(StrapiInstance(
                pid: root,
                cwd: cwd,
                projectRoot: projectRoot(for: cwd),
                port: port,
                pids: tree,
                kind: kind,
                command: command,
                uptime: row.etimeSeconds,
                cpuPercent: cpu,
                memoryBytes: memory
            ))
        }

        // Stable, human-friendly ordering: by name, then port.
        return result.sorted {
            ($0.name.lowercased(), $0.port ?? .max) < ($1.name.lowercased(), $1.port ?? .max)
        }
    }

    // MARK: Classification

    /// Decide whether a command line is a Strapi CLI invocation, and if so how
    /// it was launched.
    ///
    /// Matching is deliberately anchored on the **script path** rather than a
    /// loose "contains strapi" test, because a Strapi project's process tree is
    /// full of near-misses that must not become rows: the `yarn develop` /
    /// `yarn-4.x.cjs develop` launchers (whose command line names no strapi
    /// script), `nx` daemons and plugin workers living under a
    /// `my-strapi-app/node_modules` path, and `esbuild --service` helpers.
    /// All of those contain the substring "strapi" via their path.
    static func classify(_ command: String) -> (InstanceKind, StrapiCommand)? {
        let args = tokenize(command)
        // Find the script argument: the first token that looks like a strapi
        // entry point. Skipping the interpreter also skips `.../bin/node`.
        guard let scriptIndex = args.firstIndex(where: { isStrapiEntryPoint($0) }) else { return nil }

        // The subcommand is the next non-flag token after the script.
        let subcommand = args
            .dropFirst(scriptIndex + 1)
            .first { !$0.hasPrefix("-") }
        // A bare `strapi` with no subcommand is a help/version invocation, not a
        // server — and `strapi build` / `strapi ts:generate-types` are one-shot
        // tasks that would flicker in and out of the list. Only long-running
        // server commands qualify.
        guard let subcommand, subcommand == "develop" || subcommand == "start" else { return nil }

        let script = args[scriptIndex]
        // A monorepo run executes the package source directly; a generated app
        // runs the copy installed into its own node_modules.
        let isMonorepo = script.contains("/packages/core/strapi/bin/")
            && !script.contains("/node_modules/")
        return (isMonorepo ? .monorepo : .app, StrapiCommand(argument: subcommand))
    }

    /// True when a token is a path to a Strapi CLI entry point.
    ///
    /// Covers the forms seen in the wild:
    /// - `…/node_modules/.bin/strapi`                     (generated app)
    /// - `…/node_modules/@strapi/strapi/bin.js`           (direct bin)
    /// - `…/packages/core/strapi/bin/strapi.js`           (monorepo checkout)
    private static func isStrapiEntryPoint(_ token: String) -> Bool {
        guard token.contains("/") || token == "strapi" else { return false }
        let name = (token as NSString).lastPathComponent
        if name == "strapi" || name == "strapi.js" { return true }
        // `@strapi/strapi/bin.js` — the file is `bin.js`, so key off the parent.
        if name == "bin.js" || name == "bin.mjs" {
            return token.contains("/@strapi/strapi/") || token.contains("/strapi/")
        }
        return false
    }

    /// Split a command line into tokens, honouring the quoting `ps` preserves
    /// for paths containing spaces (common on macOS — `~/My Projects/…`).
    static func tokenize(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let active = quote {
                if char == active { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == " " {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    // MARK: Folder matching

    /// True when `cwd` sits inside one of the watch folders, within its depth.
    ///
    /// Depth counts path components below the folder, so depth 0 means the cwd
    /// must equal the folder and depth 2 admits `folder/a/b`.
    static func matches(cwd: String, folders: [WatchFolder]) -> Bool {
        let target = canonicalPath(cwd)
        return folders.contains { folder in
            let root = canonicalPath(folder.path)
            if target == root { return true }
            guard target.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return false }
            let relative = target.dropFirst(root.hasSuffix("/") ? root.count : root.count + 1)
            let levels = relative.split(separator: "/").count
            return levels <= max(0, folder.depth)
        }
    }

    /// Resolve symlinks and standardise, so `/tmp/x` and `/private/tmp/x`
    /// compare equal. Shared by the folder filter and the project-root walk.
    static func canonicalPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        return url.resolvingSymlinksInPath().path
    }

    // MARK: Project root

    /// Walk up from `cwd` to the folder that best represents "the project" — the
    /// one a click should open in the IDE.
    ///
    /// Prefers the **outermost** enclosing package/repo root, which is what makes
    /// a monorepo instance launched from `examples/getstarted` open the whole
    /// checkout rather than just the example app. Stops at `/` or the home
    /// directory. Falls back to `cwd` when nothing is found.
    static func projectRoot(for cwd: String,
                            fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String {
        let home = canonicalPath(FileManager.default.homeDirectoryForCurrentUser.path)
        var current = canonicalPath(cwd)
        var best: String?

        while current != "/" && current != home && !current.isEmpty {
            // A `.git` directory is the strongest signal of a project boundary,
            // and it wins outright: for a monorepo run it lands on the checkout
            // root, which is what we want to open.
            if fileExists(current + "/.git") {
                best = current
            } else if fileExists(current + "/package.json") && best == nil {
                // Remember the innermost package.json only until something
                // better (an enclosing repo) turns up.
                best = current
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return best ?? canonicalPath(cwd)
    }

    // MARK: System readers

    /// Parse `ps -A` into rows. One call per refresh for the whole table.
    static func processRows() -> [ProcessRow] {
        let result = Shell.run("ps", ["-Ao", psFormat], timeout: 10)
        guard result.ok else { return [] }
        return parsePS(result.stdout)
    }

    /// Parse the output of `ps -Ao pid=,ppid=,etime=,time=,rss=,command=`.
    static func parsePS(_ output: String) -> [ProcessRow] {
        var rows: [ProcessRow] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // Split off the five fixed numeric fields; the rest is the command.
            let parts = trimmed.split(separator: " ", maxSplits: 5,
                                      omittingEmptySubsequences: true)
            guard parts.count == 6,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]) else { continue }
            // `ps` reports rss in kilobytes.
            let rssKB = UInt64(parts[4]) ?? 0
            rows.append(ProcessRow(
                pid: pid,
                ppid: ppid,
                etimeSeconds: parseETime(String(parts[2])),
                cpuSeconds: parseCPUTime(String(parts[3])),
                rssBytes: rssKB * 1024,
                command: String(parts[5])
            ))
        }
        return rows
    }

    /// Parse the cumulative CPU time `ps` prints as `M:SS.ss`, or `H:MM:SS.ss`
    /// once a process has burned more than an hour of CPU.
    static func parseCPUTime(_ raw: String) -> TimeInterval {
        let parts = raw.trimmingCharacters(in: .whitespaces)
            .split(separator: ":")
            .map { Double($0) ?? 0 }
        switch parts.count {
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        case 2: return parts[0] * 60 + parts[1]
        case 1: return parts[0]
        default: return 0
        }
    }

    /// Parse the three shapes `ps` uses for elapsed time:
    /// `MM:SS`, `HH:MM:SS`, and `DD-HH:MM:SS`.
    static func parseETime(_ raw: String) -> TimeInterval? {
        var value = raw.trimmingCharacters(in: .whitespaces)
        var days = 0.0
        if let dash = value.firstIndex(of: "-") {
            days = Double(value[value.startIndex..<dash]) ?? 0
            value = String(value[value.index(after: dash)...])
        }
        let parts = value.split(separator: ":").map { Double($0) ?? 0 }
        let hms: Double
        switch parts.count {
        case 3: hms = parts[0] * 3600 + parts[1] * 60 + parts[2]
        case 2: hms = parts[0] * 60 + parts[1]
        case 1: hms = parts[0]
        default: return nil
        }
        return days * 86_400 + hms
    }

    /// Map pid → listening TCP port, from a single `lsof` call.
    ///
    /// A process can hold the same port on several file descriptors (Strapi's
    /// server shows up twice), so the first port seen per pid wins.
    static func listeningPorts() -> [Int32: Int] {
        // -FpPn gives machine-readable field output: `p<pid>` starts a process
        // block, `n<name>` carries the address. -P/-n skip port- and host-name
        // lookups, which is what keeps this fast.
        let result = Shell.run("lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"], timeout: 10)
        // `lsof` exits non-zero when some file systems are unreachable even
        // though it printed usable output, so parse regardless of status.
        return parseLSOF(result.stdout)
    }

    /// Parse `lsof -F` field output into pid → port.
    static func parseLSOF(_ output: String) -> [Int32: Int] {
        var ports: [Int32: Int] = [:]
        var currentPid: Int32?
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let marker = line.first else { continue }
            let value = String(line.dropFirst())
            switch marker {
            case "p":
                currentPid = Int32(value)
            case "n":
                guard let pid = currentPid, ports[pid] == nil else { continue }
                if let port = parsePort(value) { ports[pid] = port }
            default:
                continue
            }
        }
        return ports
    }

    /// Extract the port from an lsof address such as `*:1337`, `127.0.0.1:1337`
    /// or `[::1]:1337`. Ignores peer addresses (`->`), which aren't listeners.
    static func parsePort(_ address: String) -> Int? {
        guard !address.contains("->") else { return nil }
        guard let colon = address.lastIndex(of: ":") else { return nil }
        return Int(address[address.index(after: colon)...])
    }

    /// Resolve the working directory of each pid.
    ///
    /// `lsof -d cwd` is the only way to read another process's cwd on macOS
    /// without elevated privileges (`/proc` doesn't exist), but it's batched:
    /// all pids go in one call via `-p a,b,c`.
    static func workingDirectories(pids: [Int32]) -> [Int32: String] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).joined(separator: ",")
        let result = Shell.run("lsof", ["-a", "-p", list, "-d", "cwd", "-Fpn"], timeout: 10)
        return parseCWD(result.stdout)
    }

    /// Parse `lsof -Fpn -d cwd` field output into pid → cwd.
    static func parseCWD(_ output: String) -> [Int32: String] {
        var cwds: [Int32: String] = [:]
        var currentPid: Int32?
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let marker = line.first else { continue }
            let value = String(line.dropFirst())
            switch marker {
            case "p":
                currentPid = Int32(value)
            case "n":
                guard let pid = currentPid, cwds[pid] == nil, value.hasPrefix("/") else { continue }
                cwds[pid] = value
            default:
                continue
            }
        }
        return cwds
    }

    /// Every pid in `root`'s tree, root first, in breadth-first order.
    static func descendants(of root: Int32, children: [Int32: [Int32]]) -> [Int32] {
        var result: [Int32] = [root]
        var queue = children[root] ?? []
        var seen: Set<Int32> = [root]
        while let next = queue.first {
            queue.removeFirst()
            // Guard against a cycle in a malformed table: without this, a pid
            // that appears as its own ancestor would loop forever.
            guard !seen.contains(next) else { continue }
            seen.insert(next)
            result.append(next)
            queue.append(contentsOf: children[next] ?? [])
        }
        return result
    }
}
