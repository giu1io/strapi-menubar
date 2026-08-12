import Testing
import Foundation
@testable import StrapiMenuBarCore

@Suite("instance model")
struct StrapiInstanceTests {

    private func instance(cwd: String, root: String, port: Int? = 1337) -> StrapiInstance {
        StrapiInstance(pid: 1, cwd: cwd, projectRoot: root, port: port)
    }

    @Test("name comes from the project root, not the cwd")
    func name() {
        let i = instance(cwd: "/a/strapi/examples/getstarted", root: "/a/strapi")
        #expect(i.name == "strapi")
    }

    /// For a monorepo run the cwd is the interesting extra detail, shown relative
    /// to the root so the name isn't repeated in the caption.
    @Test("subtitle is the cwd relative to the project root")
    func subtitleRelative() {
        let i = instance(cwd: "/a/strapi/examples/getstarted", root: "/a/strapi")
        #expect(i.subtitle == "examples/getstarted")
    }

    @Test("subtitle is the full path when cwd is the project root")
    func subtitleSame() {
        let i = instance(cwd: "/a/shop", root: "/a/shop")
        #expect(i.subtitle == "/a/shop")
    }

    @Test("admin URL uses the detected port")
    func adminURL() {
        #expect(instance(cwd: "/a", root: "/a", port: 1360).adminURL == "http://localhost:1360/admin")
    }

    @Test("no port means no admin URL rather than a wrong default")
    func adminURLMissing() {
        #expect(instance(cwd: "/a", root: "/a", port: nil).adminURL == nil)
    }

    @Test("pids defaults to the root pid when none are supplied")
    func pidsDefault() {
        #expect(StrapiInstance(pid: 42, cwd: "/a", projectRoot: "/a").pids == [42])
    }

    @Test("uptime renders compactly", arguments: [
        (45.0, "45s"), (377.0, "6m"), (56_165.0, "15h 36m"), (180_000.0, "2d 2h")
    ])
    func uptimeLabel(seconds: Double, expected: String) {
        var i = instance(cwd: "/a", root: "/a")
        i.uptime = seconds
        #expect(i.uptimeLabel == expected)
    }

    @Test("memory renders as MB then GB")
    func memoryLabel() {
        var i = instance(cwd: "/a", root: "/a")
        i.memoryBytes = 184 * 1_048_576
        #expect(i.memoryLabel == "184 MB")
        i.memoryBytes = 2 * 1_073_741_824
        #expect(i.memoryLabel == "2.0 GB")
    }

    @Test("missing metrics render as nil so the row can omit them")
    func missingMetrics() {
        let i = instance(cwd: "/a", root: "/a")
        #expect(i.uptimeLabel == nil)
        #expect(i.memoryLabel == nil)
        #expect(i.cpuLabel == nil)
    }
}

@Suite("watch folder")
struct WatchFolderTests {

    @Test("depth label reads naturally", arguments: [
        (0, "this folder only"), (1, "1 level deep"), (3, "3 levels deep")
    ])
    func depthLabel(depth: Int, expected: String) {
        #expect(WatchFolder(path: "/a", depth: depth).depthLabel == expected)
    }

    @Test("name is the last path component")
    func name() {
        #expect(WatchFolder(path: "/Users/g/test-projects", depth: 1).name == "test-projects")
    }

    @Test("round-trips through Codable so settings persist")
    func codable() throws {
        let folder = WatchFolder(path: "/a/b", depth: 4)
        let decoded = try JSONDecoder().decode(WatchFolder.self, from: JSONEncoder().encode(folder))
        #expect(decoded == folder)
    }
}

@Suite("command parsing")
struct StrapiCommandTests {

    @Test("maps known subcommands")
    func known() {
        #expect(StrapiCommand(argument: "develop") == .develop)
        #expect(StrapiCommand(argument: "start") == .start)
        #expect(StrapiCommand(argument: "console") == .other)
    }
}
