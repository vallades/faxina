import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct BatteryModelTests {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    @Test func notesTheDayOnce() async throws {
        let box = try Sandbox()
        var environment = box.environment
        let asked = Count()
        environment.monitor.charge = { BatteryCharge(percent: 50, isCharging: false, isPluggedIn: true, minutesLeft: nil) }
        environment.monitor.health = {
            asked.add()
            return BatteryHealth(capacity: 84, cycles: 612, condition: .normal)
        }
        #expect(environment.monitorHistory.fileURL.path.hasPrefix(box.url("home").path))
        let model = BatteryModel(environment: environment)
        await model.noteToday()
        await model.noteToday()
        // Another run of the app, on the same day.
        let second = BatteryModel(environment: environment)
        await second.noteToday()
        #expect(asked.value == 1)
        #expect(second.days.count == 1)
        #expect(second.days.first?.capacity == 84)
        #expect(second.days.first?.free == 40_000_000)
        #expect(second.earlierSpace == nil)
        // Only these: the file must not say what the person has open.
        let line = try String(contentsOf: environment.monitorHistory.fileURL, encoding: .utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["date", "capacity", "cycles", "free", "total"])
    }

    /// The line of a day is written once: without the battery, it would be missing for good.
    @Test func aFailedReadingIsTriedAgain() async throws {
        let box = try Sandbox()
        var environment = box.environment
        let asked = Count()
        environment.monitor.charge = { BatteryCharge(percent: 50, isCharging: false, isPluggedIn: true, minutesLeft: nil) }
        environment.monitor.health = {
            asked.add()
            return asked.value == 1 ? nil : BatteryHealth(capacity: 84, cycles: 612, condition: .normal)
        }
        let model = BatteryModel(environment: environment)
        await model.noteToday()
        #expect(model.days.isEmpty)
        await model.noteToday()
        #expect(model.days.map(\.capacity) == [84])
    }

    /// When macOS never says, the disk is still worth a line.
    @Test func afterSomeFailuresNotesOnlyTheDisk() async throws {
        let box = try Sandbox()
        var environment = box.environment
        environment.monitor.charge = { BatteryCharge(percent: 50, isCharging: false, isPluggedIn: true, minutesLeft: nil) }
        let model = BatteryModel(environment: environment)
        for _ in 0..<3 { await model.noteToday() }
        #expect(model.days.map(\.free) == [40_000_000])
    }

    @Test func shortLooksAskAboutTheBatteryOnce() async throws {
        let box = try Sandbox()
        var environment = box.environment
        let asked = Count()
        environment.monitor.charge = { BatteryCharge(percent: 50, isCharging: false, isPluggedIn: true, minutesLeft: nil) }
        environment.monitor.health = {
            asked.add()
            Thread.sleep(forTimeInterval: 0.3)
            return BatteryHealth(capacity: 84, cycles: 612, condition: .normal)
        }
        let model = BatteryModel(environment: environment)
        for _ in 0..<4 {
            let look = Task { await model.watch() }
            try await Task.sleep(for: .milliseconds(40))
            look.cancel()
        }
        await model.noteToday()
        #expect(asked.value == 1)
        #expect(model.health?.capacity == 84)
    }

    @Test func aMacWithoutBatteryNotesTheDisk() async throws {
        let box = try Sandbox()
        var environment = box.environment
        let asked = Count()
        environment.monitor.health = {
            asked.add()
            return nil
        }
        let model = BatteryModel(environment: environment)
        await model.noteToday()
        #expect(asked.value == 0)
        #expect(model.days.map(\.capacity) == [nil])
        #expect(model.days.first?.total == 100_000_000)
    }

    @Test func comparesTheSpaceWithTheLastMonth() async throws {
        let box = try Sandbox()
        let environment = box.environment
        let now = Date()
        for (days, free) in [(40.0, 1), (20.0, 2), (5.0, 3)] as [(Double, Int64)] {
            try environment.monitorHistory.note(
                MonitorDay(date: now.addingTimeInterval(-days * 86_400), capacity: nil, cycles: nil, free: free, total: 9))
        }
        let model = BatteryModel(environment: environment)
        await model.readDays()
        #expect(model.earlierSpace?.free == 2)
    }

    @Test func aBrokenHistoryIsSaid() async throws {
        let box = try Sandbox()
        let environment = box.environment
        let file = environment.monitorHistory.fileURL
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let model = BatteryModel(environment: environment)
        await model.noteToday()
        #expect(model.errorMessage != nil)
    }

    @Test func saysOnlyWhatIsKnown() {
        let service = BatteryText.summary(BatteryHealth(capacity: nil, cycles: 1, condition: .service))
        #expect(service == "O macOS recomenda levar a bateria para manutenção.")
        #expect(BatteryText.summary(nil).isEmpty)
        #expect(BatteryText.summary(BatteryHealth(capacity: 84, cycles: 1, condition: .normal)).contains("comparação"))
    }

    @Test func writesTimesInWords() {
        #expect(BatteryText.duration(45) == "45 min")
        #expect(BatteryText.duration(120) == "2 h")
        #expect(BatteryText.duration(200) == "3 h 20 min")
        #expect(BatteryText.time(BatteryCharge(percent: 9, isCharging: false, isPluggedIn: false, minutesLeft: nil)) == "Calculando")
        #expect(MonitorText.change(from: (Date(), 10), to: 20).hasPrefix("Quase igual"))
        #expect(MonitorText.change(from: (Date(), 52_000_000_000), to: 40_000_000_000).hasPrefix("12,0 GB a menos"))
    }
}
