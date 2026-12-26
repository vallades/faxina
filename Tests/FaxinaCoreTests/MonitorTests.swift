import Darwin
import Foundation
import Testing

@testable import FaxinaCore

@Suite struct SystemSamplerTests {
    @Test func processorIsWhatChangedBetweenTheReadings() {
        let first = CPUTicks(user: 100, system: 50, idle: 1000, nice: 0)
        let second = CPUTicks(user: 120, system: 60, idle: 1060, nice: 10)
        #expect(second.use(since: first) == 0.4)
        #expect(first.use(since: first) == nil)
    }

    @Test func countersThatStartOverStillCount() {
        let first = CPUTicks(user: .max - 9, system: 0, idle: .max - 29, nice: 0)
        let second = CPUTicks(user: 10, system: 0, idle: 30, nice: 0)
        #expect(second.use(since: first) == 0.25)
    }

    @Test func usedMemoryNeverPassesTheTotal() {
        let memory = MemoryUse(total: 100, apps: 60, wired: 30, compressed: 20, pressure: nil)
        #expect(memory.used == 100)
        #expect(MemoryUse(total: 100, apps: 10, wired: 20, compressed: 30, pressure: nil).used == 60)
    }

    @Test func pressureTheSystemMayInventLaterIsNotGuessed() {
        #expect(SystemSampler.pressure(1) == .normal)
        #expect(SystemSampler.pressure(2) == .high)
        #expect(SystemSampler.pressure(4) == .critical)
        #expect(SystemSampler.pressure(0) == nil)
        #expect(SystemSampler.pressure(3) == nil)
    }

    @Test func thisMacAnswers() throws {
        let memory = try #require(SystemSampler.memory())
        #expect(memory.total == Int64(ProcessInfo.processInfo.physicalMemory))
        #expect(memory.wired > 0 && memory.used > memory.wired)
        #expect(SystemSampler.cpu() != nil)
    }

    @Test func memoryIsWrittenInUnitsOf1024() {
        #expect(DisplayText.memory(17_179_869_184) == "16 GB")
        #expect(DisplayText.memory(10_522_669_875) == "9,8 GB")
        #expect(DisplayText.memory(300 << 20) == "300 MB")
        #expect(DisplayText.memory(0) == "0 kB")
        #expect(DisplayText.memory(Int64(1023.6 * 1_048_576)) == "1 GB")
        #expect(DisplayText.memory(Int64(1023.7 * 1024)) == "1 MB")
        #expect(DisplayText.percent(0.4662, decimals: 1) == "46,6%")
        #expect(DisplayText.percent(0.454) == "45%")
    }
}

@Suite struct ProcessSamplerTests {
    private func process(
        _ pid: Int32, _ path: String, memory: Int64 = 10, cpu: UInt64 = 0, energy: UInt64 = 0, startedAt: UInt64 = 1
    ) -> ProcessUse {
        ProcessUse(pid: pid, startedAt: startedAt, path: path, memory: memory, cpuTime: cpu, energy: energy)
    }

    private func apps(_ now: [ProcessUse], since before: [ProcessUse]? = nil, open: [Int32: String] = [:]) -> [String: AppUse] {
        let found = ProcessSampler.apps(
            in: ProcessReading(time: 2000, processes: now),
            since: before.map { ProcessReading(time: 1000, processes: $0) }, openApps: open)
        return Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
    }

    private let main = "/Applications/Atlas.app/Contents/MacOS/Atlas"
    private let helper = "/Applications/Atlas.app/Contents/Frameworks/Ajuda.app/Contents/MacOS/Ajuda"

    @Test func helpersCountInTheirApp() throws {
        let found = apps(
            [process(1, main, memory: 5, cpu: 300), process(2, helper, memory: 7, cpu: 500)],
            since: [process(1, main, cpu: 100), process(2, helper, cpu: 200)])
        let app = try #require(found["/Applications/Atlas.app"])
        #expect(found.count == 1)
        #expect(app.name == "Atlas")
        #expect(app.appPath == "/Applications/Atlas.app")
        #expect(app.memory == 12)
        #expect(app.cpu == 0.5)
    }

    @Test func anOpenAppInsideAnotherCountsOnItsOwn() {
        let inner = "/Applications/Atlas.app/Contents/Frameworks/Ajuda.app"
        let found = apps([process(1, main), process(2, helper)], open: [2: inner])
        #expect(Set(found.keys) == ["/Applications/Atlas.app", inner])
    }

    /// Its files were moved aside or deleted: only macOS still knows where it was opened from.
    @Test func anAppUpdatedWhileOpenKeepsItsPlace() throws {
        for path in ["/private/tmp/velho/Atlas.app/Contents/MacOS/Atlas", "Atlas"] {
            let app = try #require(apps([process(1, path)], open: [1: "/Applications/Atlas.app"]).values.first)
            #expect(app.id == "/Applications/Atlas.app")
            #expect(app.name == "Atlas")
        }
        #expect(apps([process(1, "Atlas")])["Atlas"]?.appPath == nil)
    }

    @Test func programsWithoutAnAppGoByTheirName() throws {
        let found = apps([process(1, "/opt/a/bin/node"), process(2, "/opt/b/bin/node"), process(3, "/usr/bin/.app/x")])
        let node = try #require(found["node"])
        #expect(node.memory == 20)
        #expect(node.appPath == nil)
        #expect(found["x"] != nil)
    }

    /// Without a second reading there is nothing to say about processor and energy.
    @Test func theFirstReadingOnlyKnowsMemory() throws {
        let app = try #require(apps([process(1, main, cpu: 900, energy: 900)]).values.first)
        #expect(app.memory == 10)
        #expect(app.cpu == nil)
        #expect(app.energy == nil)
    }

    /// The old process with that number had used more, or less: either way it is another one.
    @Test func aReusedNumberIsAnotherProcess() throws {
        let found = apps(
            [process(1, main, cpu: 250, energy: 5, startedAt: 1500)], since: [process(1, "/bin/x", cpu: 200, energy: 4)])
        let app = try #require(found["/Applications/Atlas.app"])
        #expect(app.cpu == 0.25)
        #expect(app.energy == 1)
    }

    /// Its processor time is since it began, maybe days ago.
    @Test func anOldProcessSeenOnlyNowIsNotABurst() throws {
        let app = try #require(apps([process(1, main, cpu: 90_000, startedAt: 5)], since: []).values.first)
        #expect(app.cpu == 0)
    }

    @Test func aCounterThatGoesBackIsNotWork() throws {
        let found = apps([process(1, main, cpu: 10, energy: 1)], since: [process(1, main, cpu: 500, energy: 9)])
        let app = try #require(found.values.first)
        #expect(app.cpu == 0)
        #expect(app.energy == nil)
    }

    @Test func energyIsAPartOfWhatWasSpent() throws {
        let found = apps(
            [process(1, main, energy: 400), process(2, "/bin/x", energy: 200)],
            since: [process(1, main, energy: 100), process(2, "/bin/x", energy: 100)])
        #expect(try #require(found["/Applications/Atlas.app"]).energy == 0.75)
        #expect(try #require(found["x"]).energy == 0.25)
    }

    @Test func processesThatEndedLeaveNoRow() {
        #expect(apps([process(1, main)], since: [process(1, main), process(2, "/bin/x")]).count == 1)
    }

    @Test func onlyAProcessThatIsNotNewKeepsItsPath() {
        let second = Self.ticks(seconds: 1)
        func use(_ pid: Int32, startedAt: UInt64) -> ProcessUse {
            ProcessUse(pid: pid, startedAt: startedAt, path: "/bin/x", memory: 1, cpuTime: 0, energy: 0)
        }
        let reading = ProcessReading(
            time: 100 * second,
            processes: [use(1, startedAt: 0), use(2, startedAt: 95 * second), use(3, startedAt: 101 * second)])
        #expect(Set(ProcessSampler.settled(in: reading).keys) == [1])
    }

    /// The path comes from the reading before only for the same process.
    @Test func theKnownPathIsOfTheSameProcess() throws {
        let start = try #require(ProcessSampler.startTime(of: getpid()))
        func read(startedAt: UInt64, number: Int) -> String? {
            let mine = ProcessUse(pid: getpid(), startedAt: startedAt, path: "/antes", memory: 1, cpuTime: 0, energy: 0)
            let earlier = ProcessReading(
                time: startedAt + Self.ticks(seconds: 60), processes: [mine], number: number)
            return ProcessSampler.read(after: earlier).processes.first { $0.pid == getpid() }?.path
        }
        let numbers = 0..<ProcessSampler.renewal
        // Asked again once in a while: a process may become another program.
        #expect(numbers.filter { read(startedAt: start, number: $0) != "/antes" }.count == 1)
        #expect(numbers.allSatisfy { read(startedAt: start - 1, number: $0) != "/antes" })
    }

    private static func ticks(seconds: UInt64) -> UInt64 {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return seconds * 1_000_000_000 * UInt64(base.denom) / UInt64(base.numer)
    }

    /// The unit of the processor time differs between Intel and Apple silicon.
    @Test func processorTimeMatchesTheOtherWayToAsk() throws {
        func seconds() -> Double {
            var usage = Darwin.rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        let limit = seconds() + 0.05
        while seconds() < limit {}
        let before = seconds()
        let mine = try #require(ProcessSampler.read().processes.first { $0.pid == getpid() })
        let after = seconds()
        let measured = Double(mine.cpuTime) * Double(base.numer) / Double(base.denom) / 1e9
        #expect(measured >= before * 0.95 - 0.02 && measured <= after * 1.05 + 0.02)
        #expect(mine.memory > 0)
        #expect(mine.startedAt == ProcessSampler.startTime(of: getpid()))
    }

    @Test func aProcessOfTheSystemIsNotRead() {
        #expect(ProcessSampler.startTime(of: 1) == nil)
    }
}
