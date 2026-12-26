import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

extension MonitorSource {
    /// A Mac that says nothing. No test looks at the real processes, much less closes one.
    static let none = MonitorSource(
        memory: { nil }, cpu: { nil }, processes: { _ in ProcessReading(time: 0, processes: []) }, openApps: { [] },
        quit: { _ in })
}

/// A made up Mac, with apps that close or refuse to.
@MainActor private final class FakeMac {
    nonisolated final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var _processes: [ProcessUse] = []
        private var _memory: MemoryUse?
        private var _reads = 0
        var processes: [ProcessUse] {
            get { lock.withLock { _processes } }
            set { lock.withLock { _processes = newValue } }
        }
        var memory: MemoryUse? {
            get { lock.withLock { _memory } }
            set { lock.withLock { _memory = newValue } }
        }
        var reads: Int { lock.withLock { _reads } }
        func read() -> ProcessReading {
            lock.withLock {
                _reads += 1
                return ProcessReading(time: UInt64(_reads) * 1000, processes: _processes)
            }
        }
        func ticks() -> CPUTicks {
            let reads = UInt32(reads)
            return CPUTicks(user: reads * 30, system: 0, idle: reads * 70, nice: 0)
        }
    }

    let shared = Shared()
    var open: [OpenApp] = []
    var asked: [OpenApp] = []
    var closes = true

    func add(_ name: String, pid: Int32, memory: Int64, canQuit: Bool = true) {
        let path = "/Aplicativos/\(name).app"
        shared.processes.append(
            ProcessUse(pid: pid, startedAt: 1, path: path + "/Contents/MacOS/x", memory: memory, cpuTime: 0, energy: 0))
        open.append(OpenApp(pid: pid, startedAt: 1, path: path, name: name, canQuit: canQuit))
    }

    func model() throws -> MonitorModel {
        let shared = shared
        var environment = try Sandbox().environment
        environment.monitor = MonitorSource(
            memory: { shared.memory }, cpu: { shared.ticks() }, processes: { _ in shared.read() },
            openApps: { self.open },
            quit: { app in
                self.asked.append(app)
                if self.closes { self.open.removeAll { $0 == app } }
            })
        let model = MonitorModel(environment: environment)
        model.patience = .milliseconds(300)
        model.interval = .milliseconds(20)
        model.firstInterval = .milliseconds(20)
        return model
    }
}

@MainActor @Suite struct MonitorModelTests {
    private func until(_ condition: @MainActor () -> Bool) async throws {
        // Long: the other tests may keep every thread busy for a while.
        let limit = ContinuousClock.now + .seconds(120)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test func readsOnlyWhileSomeoneIsLooking() async throws {
        let mac = FakeMac()
        let model = try mac.model()
        #expect(mac.shared.reads == 0)
        let one = Task { await model.watch() }
        let other = Task { await model.watch() }
        try await until { model.cpuHistory.count >= 2 }
        #expect(model.cpu == 0.3)
        one.cancel()
        await one.value
        let reads = mac.shared.reads
        try await until { mac.shared.reads > reads + 1 }
        other.cancel()
        await other.value
        try await Task.sleep(for: .milliseconds(100))
        let last = mac.shared.reads
        try await Task.sleep(for: .milliseconds(200))
        // One may have been waiting for a thread when the watching ended.
        #expect(mac.shared.reads <= last + 1)
        // And again for whoever looks next: what was there stays until there is something newer.
        let again = Task { await model.watch() }
        try await until { mac.shared.reads > last + 1 }
        #expect(model.hasRead && model.cpu != nil)
        again.cancel()
        await again.value
    }

    @Test func ordersByWhatWasChosen() async throws {
        let mac = FakeMac()
        mac.add("Atlas", pid: 10, memory: 5)
        mac.add("Bloco", pid: 11, memory: 9)
        mac.add("Corte", pid: 12, memory: 9)
        let model = try mac.model()
        await model.read()
        #expect(model.top(2, by: .memory).map(\.name) == ["Bloco", "Corte"])
        #expect(!model.hasEnergy)
    }

    @Test func closesOnlyWhatWasAsked() async throws {
        let mac = FakeMac()
        mac.add("Atlas", pid: 10, memory: 5)
        mac.add("Bloco", pid: 11, memory: 9)
        let model = try mac.model()
        await model.read()
        let app = try #require(model.apps.first { $0.name == "Atlas" })
        let request = try #require(model.request(app))
        #expect(mac.asked.isEmpty)
        await model.quit(request)
        #expect(mac.asked.map(\.pid) == [10])
        #expect(model.apps.map(\.name) == ["Bloco"])
        #expect(model.errorMessage == nil)
    }

    @Test func saysWhenTheAppDoesNotClose() async throws {
        let mac = FakeMac()
        mac.add("Atlas", pid: 10, memory: 5)
        mac.closes = false
        let model = try mac.model()
        await model.read()
        let app = try #require(model.apps.first)
        let request = try #require(model.request(app))
        await model.quit(request)
        // Asked once: insisting would be forcing.
        #expect(mac.asked.count == 1)
        #expect(model.errorMessage?.contains("Atlas continua aberto") == true)
        #expect(model.apps.count == 1)
        #expect(model.closing.isEmpty)
        // It closed by itself later, after the person answered it.
        mac.open = []
        await model.read()
        #expect(model.errorMessage == nil)
    }

    @Test func asksEveryCopyOfAnAppAndSaysSo() async throws {
        let mac = FakeMac()
        mac.add("Atlas", pid: 10, memory: 5)
        mac.add("Atlas", pid: 11, memory: 5)
        let model = try mac.model()
        await model.read()
        let app = try #require(model.apps.first)
        let request = try #require(model.request(app))
        #expect(model.apps.count == 1)
        #expect(MonitorText.consequence(request).hasPrefix("Há 2 cópias abertas"))
        await model.quit(request)
        #expect(Set(mac.asked.map(\.pid)) == [10, 11])
    }

    /// The first of the two readings that processor and energy need says nothing about them.
    @Test func saysThatItDoesNotKnowOnlyAfterTwoReadings() async throws {
        let mac = FakeMac()
        let model = try mac.model()
        await model.read()
        #expect(!model.hasRead && model.cpu == nil)
        await model.read()
        #expect(model.hasRead && model.cpu != nil)
    }

    /// Between the question and the answer the app closed, and another took its number.
    @Test func neverClosesAnotherAppWithTheSameNumber() async throws {
        let mac = FakeMac()
        mac.add("Atlas", pid: 10, memory: 5)
        let model = try mac.model()
        await model.read()
        let app = try #require(model.apps.first)
        let request = try #require(model.request(app))
        mac.open = [OpenApp(pid: 10, startedAt: 2, path: "/Aplicativos/Atlas.app", name: "Atlas", canQuit: true)]
        await model.quit(request)
        #expect(mac.asked.isEmpty)
        #expect(mac.open.count == 1)
    }

    @Test func offersNothingForTheFinderAndForProgramsWithoutAnApp() async throws {
        let mac = FakeMac()
        mac.add("Finder", pid: 10, memory: 5, canQuit: false)
        mac.shared.processes.append(
            ProcessUse(pid: 12, startedAt: 1, path: "/opt/bin/node", memory: 9, cpuTime: 0, energy: 0))
        let model = try mac.model()
        await model.read()
        #expect(model.apps.count == 2)
        #expect(model.apps.allSatisfy { !model.canQuit($0) && model.request($0) == nil })
    }

    @Test func suggestsClosingOnlyWhenMemoryIsShort() async throws {
        let mac = FakeMac()
        mac.add("Finder", pid: 9, memory: 60, canQuit: false)
        mac.add("Atlas", pid: 10, memory: 30)
        mac.add("Bloco", pid: 11, memory: 5)
        let model = try mac.model()
        for (pressure, name) in [(.normal, nil), (.high, "Atlas"), (.critical, "Atlas"), (nil, nil)]
            as [(MemoryUse.Pressure?, String?)]
        {
            mac.shared.memory = MemoryUse(total: 100, apps: 80, wired: 5, compressed: 5, pressure: pressure)
            await model.read()
            #expect(model.heaviest?.name == name)
        }
        mac.shared.processes = mac.shared.processes.map {
            var small = $0
            small.memory = 5
            return small
        }
        mac.shared.memory?.pressure = .high
        await model.read()
        #expect(model.heaviest == nil)
    }
}
