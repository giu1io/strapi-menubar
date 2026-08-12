import Testing
import Foundation
@testable import StrapiMenuBarCore

/// The sampler exists because `ps -o pcpu` is a lifetime average and reads ~0%
/// for a long-running dev server no matter how busy it is. These tests pin the
/// delta arithmetic that replaces it.
@Suite("cpu sampler")
struct CPUSamplerTests {

    private func row(_ pid: Int32, cpuSeconds: TimeInterval) -> ProcessRow {
        ProcessRow(pid: pid, ppid: 1, etimeSeconds: 100,
                   cpuSeconds: cpuSeconds, rssBytes: 0, command: "node strapi develop")
    }

    /// The first scan has nothing to diff against, so it must report nothing
    /// rather than inventing a figure.
    @Test("first sample yields no readings")
    func firstSample() {
        var sampler = CPUSampler()
        let load = sampler.sample(rows: [row(1, cpuSeconds: 10)], now: Date())
        #expect(load.isEmpty)
    }

    /// One CPU-second consumed over two wall-clock seconds is 50% of one core.
    @Test("computes percentage from the cumulative delta")
    func computesPercentage() {
        var sampler = CPUSampler()
        let start = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 10)], now: start)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 11)],
                                  now: start.addingTimeInterval(2))
        #expect(load[1] == 50.0)
    }

    /// A process consuming no CPU between scans is genuinely idle — 0% is the
    /// right answer here, unlike the lifetime average which is 0% always.
    @Test("an idle process reads zero")
    func idle() {
        var sampler = CPUSampler()
        let start = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 10)], now: start)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 10)],
                                  now: start.addingTimeInterval(5))
        #expect(load[1] == 0.0)
    }

    /// Multi-core work can legitimately exceed 100%, and clamping would hide a
    /// genuinely saturating build.
    @Test("reports above 100% for multi-core work")
    func multiCore() {
        var sampler = CPUSampler()
        let start = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 0)], now: start)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 4)],
                                  now: start.addingTimeInterval(1))
        #expect(load[1] == 400.0)
    }

    /// A pid recycled onto a new process makes the counter jump backwards; that
    /// must not surface as negative CPU.
    @Test("a backwards counter is dropped rather than reported negative")
    func recycledPid() {
        var sampler = CPUSampler()
        let start = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 100)], now: start)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 2)],
                                  now: start.addingTimeInterval(5))
        #expect(load[1] == nil)
    }

    /// Two scans in the same instant would divide by ~zero and spike wildly.
    @Test("a zero time gap yields no readings")
    func zeroGap() {
        var sampler = CPUSampler()
        let now = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 10)], now: now)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 20)], now: now)
        #expect(load.isEmpty)
    }

    @Test("a newly appeared process is skipped until it has a baseline")
    func newProcess() {
        var sampler = CPUSampler()
        let start = Date()
        _ = sampler.sample(rows: [row(1, cpuSeconds: 10)], now: start)
        let load = sampler.sample(rows: [row(1, cpuSeconds: 11), row(2, cpuSeconds: 5)],
                                  now: start.addingTimeInterval(1))
        #expect(load[1] != nil)
        #expect(load[2] == nil)
    }
}

@Suite("cpu time parsing")
struct CPUTimeParsingTests {

    @Test("parses M:SS.ss as ps prints it")
    func minutesSeconds() {
        #expect(StrapiProcessService.parseCPUTime("0:01.13") == 1.13)
        #expect(StrapiProcessService.parseCPUTime("12:30.50") == 750.5)
    }

    /// Past an hour of consumed CPU, `ps` adds an hours field.
    @Test("parses H:MM:SS.ss")
    func hoursMinutesSeconds() {
        let expected: TimeInterval = 3600 + 2 * 60 + 3.5
        #expect(StrapiProcessService.parseCPUTime("1:02:03.50") == expected)
    }

    @Test("garbage reads as zero rather than crashing")
    func garbage() {
        #expect(StrapiProcessService.parseCPUTime("") == 0)
    }
}
