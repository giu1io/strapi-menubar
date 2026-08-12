import Testing
import Foundation
@testable import StrapiMenuBarCore

/// Fixtures are taken from real `ps`/`lsof` output on a machine running two
/// Strapi instances (a monorepo `develop` and a generated app), so the parsers
/// are tested against the exact shapes they meet in production.
@Suite("ps parsing")
struct PSParsingTests {

    /// Real output of `ps -Ao pid=,ppid=,etime=,time=,rss=,command=`.
    static let realPS = """
          71128 71127       06:17   0:01.13  19904 /Users/g/.volta/tools/image/node/24.18.0/bin/node /Users/g/projects/strapi-worktree-2/packages/core/strapi/bin/strapi.js develop
          71140 71128       06:16   0:12.39 134864 /Users/g/.volta/tools/image/node/24.18.0/bin/node /Users/g/projects/strapi-worktree-2/packages/core/strapi/bin/strapi.js develop
          12056 12045    15:36:05   0:02.79   2976 /Users/g/.volta/tools/image/node/24.18.0/bin/node /Users/g/test-projects/strapi-releases/5.52.0/app-yarn/node_modules/.bin/strapi develop
          12115 12056    15:36:03   0:50.92  14928 /Users/g/.volta/tools/image/node/24.18.0/bin/node /Users/g/test-projects/strapi-releases/5.52.0/app-yarn/node_modules/.bin/strapi develop
          71116 71115       06:18   0:00.20   1000 node /Users/g/.volta/tools/image/yarn/1.22.21/bin/yarn.js develop
          68698     1    01:02:03   0:05.00  50000 /Users/g/.volta/tools/image/node/24.18.0/bin/node /Users/g/projects/strapi-worktree-2/node_modules/nx/src/daemon/server/start.js
          71179 71140       06:10   0:00.90   8000 /Users/g/projects/strapi-worktree-2/node_modules/vite/node_modules/@esbuild/darwin-arm64/bin/esbuild --service=0.21.5 --ping
        """

    @Test("parses every field of a real ps line")
    func parsesFields() {
        let rows = StrapiProcessService.parsePS(Self.realPS)
        #expect(rows.count == 7)
        let root = rows.first { $0.pid == 71128 }
        #expect(root?.ppid == 71127)
        #expect(root?.cpuSeconds == 1.13)
        // ps reports rss in KB — 19904 KB becomes bytes.
        #expect(root?.rssBytes == 19_904 * 1024)
        #expect(root?.command.hasSuffix("strapi.js develop") == true)
    }

    @Test("keeps command lines containing spaces intact")
    func commandWithSpaces() {
        let line = "  100  99  01:00  0:00.50  1024 /usr/bin/node /Users/g/My Projects/app/node_modules/.bin/strapi develop"
        let rows = StrapiProcessService.parsePS(line)
        #expect(rows.count == 1)
        #expect(rows[0].command == "/usr/bin/node /Users/g/My Projects/app/node_modules/.bin/strapi develop")
    }

    @Test("skips malformed and header lines")
    func skipsGarbage() {
        let rows = StrapiProcessService.parsePS("PID PPID ELAPSED\nnot a row\n\n  1 0 00:01 0:00.10 100 /sbin/launchd")
        #expect(rows.count == 1)
        #expect(rows[0].pid == 1)
    }
}

@Suite("etime parsing")
struct ETimeTests {

    @Test("MM:SS")
    func minutesSeconds() {
        #expect(StrapiProcessService.parseETime("06:17") == 377)
    }

    @Test("HH:MM:SS")
    func hoursMinutesSeconds() {
        #expect(StrapiProcessService.parseETime("15:36:05") == 56_165)
    }

    /// The shape that's easy to miss: `ps` switches to `DD-HH:MM:SS` past a day,
    /// and treating the dash as part of the hours field silently ruins uptime.
    @Test("DD-HH:MM:SS")
    func daysHoursMinutesSeconds() {
        let expected: TimeInterval = 86_400 + 4 * 3600 + 40 * 60 + 39
        #expect(StrapiProcessService.parseETime("01-04:40:39") == expected)
    }

    @Test("garbage returns nil rather than zero")
    func garbage() {
        #expect(StrapiProcessService.parseETime("") == nil)
    }
}

@Suite("classification")
struct ClassificationTests {

    @Test("monorepo develop is recognised")
    func monorepo() {
        let command = "/Users/g/.volta/bin/node /Users/g/projects/strapi/packages/core/strapi/bin/strapi.js develop"
        let result = StrapiProcessService.classify(command)
        #expect(result?.0 == .monorepo)
        #expect(result?.1 == .develop)
    }

    @Test("generated app via node_modules/.bin is recognised as an app")
    func generatedApp() {
        let command = "/Users/g/.volta/bin/node /Users/g/apps/shop/node_modules/.bin/strapi develop"
        let result = StrapiProcessService.classify(command)
        #expect(result?.0 == .app)
        #expect(result?.1 == .develop)
    }

    @Test("@strapi/strapi/bin.js is recognised")
    func scopedBin() {
        let command = "node /Users/g/apps/shop/node_modules/@strapi/strapi/bin.js start"
        let result = StrapiProcessService.classify(command)
        #expect(result?.0 == .app)
        #expect(result?.1 == .start)
    }

    /// A monorepo checkout's own node_modules copy is an *app*-style launch, so
    /// the monorepo test must require the path not go through node_modules.
    @Test("node_modules copy inside a monorepo is not classified as monorepo")
    func nodeModulesInsideMonorepo() {
        let command = "node /Users/g/projects/strapi/node_modules/@strapi/strapi/packages/core/strapi/bin/strapi.js develop"
        #expect(StrapiProcessService.classify(command)?.0 == .app)
    }

    /// These are the real near-misses from the process tree of a running Strapi
    /// project. Every one of them contains "strapi" somewhere in its path, so a
    /// naive substring match would turn each into a bogus row.
    @Test("near-miss processes in a Strapi project tree are rejected", arguments: [
        // The yarn launcher: names no strapi script at all.
        "node /Users/g/.volta/tools/image/yarn/1.22.21/bin/yarn.js develop",
        "/Users/g/.volta/bin/node /Users/g/projects/strapi-worktree-2/.yarn/releases/yarn-4.12.0.cjs develop",
        // nx daemon + plugin workers living under a strapi path.
        "/Users/g/.volta/bin/node /Users/g/projects/strapi-worktree-2/node_modules/nx/src/daemon/server/start.js",
        "/Users/g/.volta/bin/node /Users/g/projects/strapi-worktree-2/node_modules/nx/src/project-graph/plugins/isolation/plugin-worker /tmp/plugin.sock",
        // esbuild helper spawned by the dev server.
        "/Users/g/projects/strapi-worktree-2/node_modules/vite/node_modules/@esbuild/darwin-arm64/bin/esbuild --service=0.21.5 --ping",
        // One-shot commands: real strapi, but not long-running servers.
        "node /Users/g/apps/shop/node_modules/.bin/strapi build",
        "node /Users/g/apps/shop/node_modules/.bin/strapi ts:generate-types",
        // A bare invocation with no subcommand.
        "node /Users/g/apps/shop/node_modules/.bin/strapi",
        // An unrelated editor process that merely mentions the word.
        "/Applications/Visual Studio Code.app/Contents/MacOS/Electron /Users/g/projects/strapi/README.md"
    ])
    func rejectsNearMisses(command: String) {
        #expect(StrapiProcessService.classify(command) == nil)
    }

    @Test("tokenizer honours quoted paths with spaces")
    func tokenizerQuoting() {
        let tokens = StrapiProcessService.tokenize("node \"/Users/g/My Projects/app/node_modules/.bin/strapi\" develop")
        #expect(tokens.count == 3)
        #expect(tokens[1] == "/Users/g/My Projects/app/node_modules/.bin/strapi")
        #expect(tokens[2] == "develop")
    }
}

@Suite("lsof parsing")
struct LSOFParsingTests {

    /// Real `lsof -nP -iTCP -sTCP:LISTEN -Fpn` output. Note each process lists the
    /// same port on two file descriptors — the parser must not be confused by it.
    static let realLSOF = """
        p12056
        n*:1337
        n*:1337
        p71128
        n*:1360
        n*:1360
        p992
        n127.0.0.1:63363
        """

    @Test("maps pid to port, deduping repeated descriptors")
    func mapsPorts() {
        let ports = StrapiProcessService.parseLSOF(Self.realLSOF)
        #expect(ports[12056] == 1337)
        #expect(ports[71128] == 1360)
        #expect(ports[992] == 63363)
        #expect(ports.count == 3)
    }

    @Test("parses IPv6 and wildcard addresses, ignores peers")
    func portShapes() {
        #expect(StrapiProcessService.parsePort("*:1337") == 1337)
        #expect(StrapiProcessService.parsePort("127.0.0.1:1337") == 1337)
        #expect(StrapiProcessService.parsePort("[::1]:1337") == 1337)
        // An established connection, not a listener.
        #expect(StrapiProcessService.parsePort("127.0.0.1:5432->127.0.0.1:12345") == nil)
    }

    @Test("parses cwd field output, taking the first absolute path per pid")
    func parsesCWD() {
        let output = """
            p71140
            n/Users/g/projects/strapi-worktree-2/examples/getstarted
            p12115
            n/Users/g/test-projects/strapi-releases/5.52.0/app-yarn
            """
        let cwds = StrapiProcessService.parseCWD(output)
        #expect(cwds[71140] == "/Users/g/projects/strapi-worktree-2/examples/getstarted")
        #expect(cwds[12115] == "/Users/g/test-projects/strapi-releases/5.52.0/app-yarn")
    }
}

@Suite("folder matching")
struct FolderMatchingTests {

    @Test("depth 0 matches only the folder itself")
    func depthZero() {
        let folders = [WatchFolder(path: "/tmp/watch", depth: 0)]
        #expect(StrapiProcessService.matches(cwd: "/tmp/watch", folders: folders))
        #expect(!StrapiProcessService.matches(cwd: "/tmp/watch/app", folders: folders))
    }

    @Test("depth n admits exactly n levels below")
    func depthN() {
        let folders = [WatchFolder(path: "/tmp/watch", depth: 2)]
        #expect(StrapiProcessService.matches(cwd: "/tmp/watch/a", folders: folders))
        #expect(StrapiProcessService.matches(cwd: "/tmp/watch/a/b", folders: folders))
        #expect(!StrapiProcessService.matches(cwd: "/tmp/watch/a/b/c", folders: folders))
    }

    /// The real layout that motivated configurable depth: the app-yarn instance
    /// sits three levels under ~/test-projects.
    @Test("real nested release-test layout needs depth 3")
    func realLayout() {
        let cwd = "/Users/g/test-projects/strapi-releases/5.52.0/app-yarn"
        #expect(!StrapiProcessService.matches(cwd: cwd, folders: [WatchFolder(path: "/Users/g/test-projects", depth: 2)]))
        #expect(StrapiProcessService.matches(cwd: cwd, folders: [WatchFolder(path: "/Users/g/test-projects", depth: 3)]))
    }

    /// `/a/foo` must not be considered inside `/a/fo`.
    @Test("prefix matching respects component boundaries")
    func prefixBoundary() {
        let folders = [WatchFolder(path: "/tmp/fo", depth: 5)]
        #expect(!StrapiProcessService.matches(cwd: "/tmp/foo/app", folders: folders))
    }

    @Test("any of several folders may match")
    func multipleFolders() {
        let folders = [
            WatchFolder(path: "/tmp/a", depth: 0),
            WatchFolder(path: "/tmp/b", depth: 1)
        ]
        #expect(StrapiProcessService.matches(cwd: "/tmp/b/app", folders: folders))
    }
}

@Suite("project root")
struct ProjectRootTests {

    /// A monorepo instance runs from `examples/getstarted`, but a click should
    /// open the checkout root — the folder with `.git`.
    @Test("prefers the enclosing git root over an inner package.json")
    func gitRootWins() {
        let cwd = "/Users/g/projects/strapi/examples/getstarted"
        let existing: Set<String> = [
            "/Users/g/projects/strapi/examples/getstarted/package.json",
            "/Users/g/projects/strapi/package.json",
            "/Users/g/projects/strapi/.git"
        ]
        let root = StrapiProcessService.projectRoot(for: cwd, fileExists: { existing.contains($0) })
        #expect(root == "/Users/g/projects/strapi")
    }

    @Test("falls back to the nearest package.json when there is no repo")
    func packageJSONFallback() {
        let cwd = "/Users/g/apps/shop"
        let existing: Set<String> = ["/Users/g/apps/shop/package.json"]
        let root = StrapiProcessService.projectRoot(for: cwd, fileExists: { existing.contains($0) })
        #expect(root == "/Users/g/apps/shop")
    }

    @Test("falls back to the cwd when nothing is found")
    func noMarkers() {
        let root = StrapiProcessService.projectRoot(for: "/tmp/nothing/here", fileExists: { _ in false })
        #expect(root == "/tmp/nothing/here")
    }
}

@Suite("process tree")
struct ProcessTreeTests {

    @Test("collects descendants breadth-first with the root first")
    func descendants() {
        let children: [Int32: [Int32]] = [1: [2, 3], 2: [4], 3: [], 4: []]
        #expect(StrapiProcessService.descendants(of: 1, children: children) == [1, 2, 3, 4])
    }

    /// A malformed table that makes a pid its own ancestor must not hang the scan.
    @Test("a cycle terminates instead of looping forever")
    func cycle() {
        let children: [Int32: [Int32]] = [1: [2], 2: [1]]
        #expect(StrapiProcessService.descendants(of: 1, children: children) == [1, 2])
    }
}

@Suite("instance assembly")
struct InstanceAssemblyTests {

    /// The whole pipeline against the real two-instance process table.
    private func build(folders: [WatchFolder],
                       cpuLoad: [Int32: Double] = [:]) -> [StrapiInstance] {
        let rows = StrapiProcessService.parsePS(PSParsingTests.realPS)
        let ports: [Int32: Int] = [12056: 1337, 71128: 1360]
        let cwds: [Int32: String] = [
            71128: "/Users/g/projects/strapi-worktree-2/examples/getstarted",
            12056: "/Users/g/test-projects/strapi-releases/5.52.0/app-yarn"
        ]
        return StrapiProcessService.instances(
            from: rows,
            ports: ports,
            folders: folders,
            cpuLoad: cpuLoad,
            cwdResolver: { pids in cwds.filter { pids.contains($0.key) } }
        )
    }

    private var allFolders: [WatchFolder] {
        [
            WatchFolder(path: "/Users/g/projects", depth: 3),
            WatchFolder(path: "/Users/g/test-projects", depth: 3)
        ]
    }

    /// The forked reload child must not become a second row: Strapi's CLI runs
    /// `strapi.js develop` twice, parent and child, for one logical instance.
    @Test("collapses the forked child into a single row per instance")
    func collapsesForkedChild() {
        let instances = build(folders: allFolders)
        #expect(instances.count == 2)
        #expect(Set(instances.map(\.pid)) == [71128, 12056])
    }

    @Test("attributes the tree's pids, port and summed memory to the root")
    func aggregates() throws {
        let instances = build(folders: allFolders)
        let monorepo = try #require(instances.first { $0.pid == 71128 })
        // root + forked child + esbuild helper
        #expect(monorepo.pids == [71128, 71140, 71179])
        #expect(monorepo.port == 1360)
        #expect(monorepo.kind == .monorepo)
        #expect(monorepo.memoryBytes == (19_904 + 134_864 + 8_000) * 1024)
    }

    /// The forked child does the real work, so a tree's CPU must include it —
    /// reporting only the root would show ~0% for a busy instance.
    @Test("sums live CPU across the whole tree")
    func sumsCPU() throws {
        let load: [Int32: Double] = [71128: 0.5, 71140: 30.0, 71179: 1.5]
        let instances = build(folders: allFolders, cpuLoad: load)
        let monorepo = try #require(instances.first { $0.pid == 71128 })
        #expect(monorepo.cpuPercent == 32.0)
    }

    /// With no sample yet, CPU must be absent rather than a misleading 0%.
    @Test("CPU is nil before the sampler has a baseline")
    func cpuNilOnFirstScan() throws {
        let instances = build(folders: allFolders)
        #expect(try #require(instances.first).cpuPercent == nil)
    }

    @Test("uses the root's own elapsed time for uptime")
    func uptime() {
        let instances = build(folders: allFolders)
        #expect(instances.first { $0.pid == 71128 }?.uptime == 377)
    }

    @Test("filters out instances outside the watched folders")
    func filters() {
        let instances = build(folders: [WatchFolder(path: "/Users/g/projects", depth: 3)])
        #expect(instances.map(\.pid) == [71128])
    }

    /// No folders configured is an explicit empty state, not "show everything".
    @Test("no folders yields no instances")
    func noFolders() {
        #expect(build(folders: []).isEmpty)
    }

    @Test("an instance whose cwd can't be read is skipped rather than guessed")
    func unreadableCWD() {
        let rows = StrapiProcessService.parsePS(PSParsingTests.realPS)
        let instances = StrapiProcessService.instances(
            from: rows, ports: [:], folders: allFolders, cwdResolver: { _ in [:] }
        )
        #expect(instances.isEmpty)
    }
}
