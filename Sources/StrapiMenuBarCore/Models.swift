import Foundation

/// A folder the user has chosen to watch for running Strapi instances.
///
/// `depth` controls how far down the tree a discovered instance may live and
/// still be attributed to this folder:
/// - `0` — only processes running in this exact folder
/// - `1` — this folder and its immediate children
/// - `n` — up to `n` levels below this folder
///
/// Matching is a pure path comparison against the process's working directory,
/// so it costs nothing per scan and never walks the filesystem. That matters:
/// a Strapi project's tree is full of `node_modules`, and a recursive directory
/// walk to find candidate folders would be both slow and pointless when the
/// process list already tells us exactly where each instance is running.
public struct WatchFolder: Codable, Identifiable, Hashable {
    public var id: UUID = UUID()
    public var path: String
    /// How many levels below `path` still count as "inside" this folder.
    public var depth: Int

    public init(id: UUID = UUID(), path: String, depth: Int = 2) {
        self.id = id
        self.path = path
        self.depth = depth
    }

    public var name: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    /// Human-readable summary of the depth setting, for Settings.
    public var depthLabel: String {
        switch depth {
        case 0:  return "this folder only"
        case 1:  return "1 level deep"
        default: return "\(depth) levels deep"
        }
    }
}

/// How a Strapi instance was launched — inferred from the resolved script path
/// of the running process.
///
/// The distinction is worth surfacing because the two behave differently: a
/// monorepo `develop` run rebuilds the framework packages it serves, while a
/// generated app just runs the published ones.
public enum InstanceKind: String, Codable, Hashable {
    /// Run from a Strapi monorepo checkout — `packages/core/strapi/bin/strapi.js`.
    case monorepo
    /// A generated project running the installed CLI — `node_modules/.bin/strapi`
    /// or `node_modules/@strapi/strapi/bin.js`.
    case app

    /// Short pill text on the row.
    public var badgeText: String {
        switch self {
        case .monorepo: return "monorepo"
        case .app:      return "app"
        }
    }

    public var helpText: String {
        switch self {
        case .monorepo: return "Running from a Strapi monorepo checkout"
        case .app:      return "Running from a generated Strapi app"
        }
    }
}

/// The Strapi CLI subcommand the instance is running.
public enum StrapiCommand: String, Codable, Hashable {
    case develop
    case start
    case other

    public init(argument: String) {
        switch argument {
        case "develop": self = .develop
        case "start":   self = .start
        default:        self = .other
        }
    }

    public var label: String {
        switch self {
        case .develop: return "develop"
        case .start:   return "start"
        case .other:   return "running"
        }
    }
}

/// One running Strapi instance.
///
/// Identity is the **root pid** of the instance's process tree, not the pid that
/// happens to hold the port: Strapi's CLI forks a child to support reload, so a
/// single logical instance spans several processes. Keying on the root keeps a
/// row stable across the child being replaced by a reload.
public struct StrapiInstance: Identifiable, Hashable {
    /// Root pid of the instance — the topmost `strapi` process in the tree.
    public let pid: Int32
    /// The directory the process was launched from (its `cwd`).
    public let cwd: String
    /// Nearest enclosing project root — the folder holding `package.json`, or
    /// the git root. This is what a row click opens. Falls back to `cwd`.
    public let projectRoot: String
    /// TCP port the instance is listening on, when it could be resolved.
    public var port: Int?
    /// Every pid in the instance's process tree, root first. Used by the kill.
    public var pids: [Int32]
    public var kind: InstanceKind
    public var command: StrapiCommand
    /// Wall-clock time the root process has been alive.
    public var uptime: TimeInterval?
    /// Live CPU percentage summed across the instance's tree, derived from the
    /// change in cumulative CPU time between two scans. Nil until a second scan
    /// has happened (there is no baseline to diff against on the first).
    public var cpuPercent: Double?
    /// Summed resident memory across the tree, in bytes.
    public var memoryBytes: UInt64?
    /// True while a kill has been issued and the process hasn't disappeared yet.
    public var isTerminating: Bool = false

    public var id: Int32 { pid }

    public init(
        pid: Int32,
        cwd: String,
        projectRoot: String,
        port: Int? = nil,
        pids: [Int32] = [],
        kind: InstanceKind = .app,
        command: StrapiCommand = .develop,
        uptime: TimeInterval? = nil,
        cpuPercent: Double? = nil,
        memoryBytes: UInt64? = nil,
        isTerminating: Bool = false
    ) {
        self.pid = pid
        self.cwd = cwd
        self.projectRoot = projectRoot
        self.port = port
        self.pids = pids.isEmpty ? [pid] : pids
        self.kind = kind
        self.command = command
        self.uptime = uptime
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.isTerminating = isTerminating
    }

    /// Display name: the project root's folder name.
    public var name: String {
        URL(fileURLWithPath: projectRoot).lastPathComponent
    }

    /// The path shown under the name. For a monorepo instance launched from a
    /// subfolder (`examples/getstarted`) the cwd is the interesting part, so we
    /// show it relative to the project root rather than repeating the name.
    public var subtitle: String {
        guard cwd != projectRoot else { return projectRoot }
        let rootWithSlash = projectRoot.hasSuffix("/") ? projectRoot : projectRoot + "/"
        if cwd.hasPrefix(rootWithSlash) {
            return String(cwd.dropFirst(rootWithSlash.count))
        }
        return cwd
    }

    /// The admin panel URL, when the port is known.
    public var adminURL: String? {
        port.map { "http://localhost:\($0)/admin" }
    }

    /// Uptime rendered compactly — `4m`, `2h 13m`, `3d 4h`.
    public var uptimeLabel: String? {
        guard let uptime, uptime >= 0 else { return nil }
        let total = Int(uptime)
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    /// Resident memory rendered as MB/GB.
    public var memoryLabel: String? {
        guard let memoryBytes else { return nil }
        let mb = Double(memoryBytes) / 1_048_576
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024)
        }
        return String(format: "%.0f MB", mb)
    }

    /// CPU rendered as a percentage. Sub-1% values keep a decimal so a mostly
    /// idle server doesn't render as a flat "0%" and read like a dead process.
    public var cpuLabel: String? {
        guard let cpuPercent else { return nil }
        if cpuPercent > 0 && cpuPercent < 1 { return String(format: "%.1f%%", cpuPercent) }
        return String(format: "%.0f%%", cpuPercent)
    }
}
