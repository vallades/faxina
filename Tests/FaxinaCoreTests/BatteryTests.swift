import Foundation
import Testing

@testable import FaxinaCore

@Suite struct BatteryReaderTests {
    private let source: [String: Any] = [
        "Type": "InternalBattery", "Is Present": true, "Current Capacity": 67, "Max Capacity": 100,
        "Is Charging": false, "Power Source State": "Battery Power", "Time to Empty": 200, "Time to Full Charge": 0,
    ]

    @Test func readsTheCharge() {
        #expect(
            BatteryReader.charge(source)
                == BatteryCharge(percent: 67, isCharging: false, isPluggedIn: false, minutesLeft: 200))
        var charging = source
        charging["Is Charging"] = true
        charging["Power Source State"] = "AC Power"
        charging["Time to Full Charge"] = 45
        #expect(
            BatteryReader.charge(charging)
                == BatteryCharge(percent: 67, isCharging: true, isPluggedIn: true, minutesLeft: 45))
        // Some Macs count in mAh.
        var raw = source
        raw["Current Capacity"] = 2500
        raw["Max Capacity"] = 5000
        #expect(BatteryReader.charge(raw)?.percent == 50)
    }

    @Test func aTimeStillBeingEstimatedIsNotATime() {
        for minutes in [-1, 0] {
            var starting = source
            starting["Time to Empty"] = minutes
            #expect(BatteryReader.charge(starting)?.minutesLeft == nil)
        }
        var plugged = source
        plugged["Power Source State"] = "AC Power"
        #expect(BatteryReader.charge(plugged)?.minutesLeft == nil)
    }

    @Test func theBatteryOfAnotherDeviceIsNotTheOneOfTheMac() {
        var ups = source
        ups["Type"] = "UPS"
        #expect(BatteryReader.charge(ups) == nil)
        var absent = source
        absent["Is Present"] = false
        #expect(BatteryReader.charge(absent) == nil)
        #expect(BatteryReader.charge([:]) == nil)
    }

    private func health(_ info: String) -> BatteryHealth? {
        BatteryReader.health(in: Data(#"{"SPPowerDataType":[{"_name":"x"},{"sppower_battery_health_info":\#(info)}]}"#.utf8))
    }

    @Test func readsTheHealth() {
        #expect(
            health(
                #"{"sppower_battery_cycle_count":612,"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"84%"}"#)
                == BatteryHealth(capacity: 84, cycles: 612, condition: .normal))
        #expect(health(#"{"sppower_battery_health":"Check Battery"}"#)?.condition == .service)
    }

    @Test func whatIsNotSaidIsNotInvented() {
        #expect(health("{}") == nil)
        #expect(health(#"{"sppower_battery_health":"Something New","sppower_battery_cycle_count":"9"}"#)
            == BatteryHealth(capacity: nil, cycles: 9, condition: nil))
        #expect(health(#"{"sppower_battery_health_maximum_capacity":"0%","sppower_battery_cycle_count":-1}"#) == nil)
        #expect(BatteryReader.health(in: Data()) == nil)
        #expect(BatteryReader.health(in: Data(#"{"SPPowerDataType":[]}"#.utf8)) == nil)
    }
}

@Suite struct MonitorHistoryTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func day(_ date: Date, _ capacity: Int?) -> MonitorDay {
        MonitorDay(date: date, capacity: capacity, cycles: 1, free: 2, total: 3)
    }

    @Test func keepsOneLineADay() throws {
        try withTemporaryDirectory { folder in
            let history = MonitorHistory(fileURL: folder.appendingPathComponent("estado/monitor.jsonl"))
            #expect(try history.days() == [])
            try history.note(day(start, 90), calendar: calendar)
            try history.note(day(start.addingTimeInterval(60), 80), calendar: calendar)
            try history.note(day(start.addingTimeInterval(86_400), nil), calendar: calendar)
            #expect(try history.days().map(\.capacity) == [90, nil])
            let mode = try FileManager.default.attributesOfItem(atPath: history.fileURL.path)[.posixPermissions]
            #expect(mode as? Int == 0o600)
        }
    }

    @Test func damagedAndFutureLinesAreLeftOut() throws {
        try withTemporaryDirectory { folder in
            let history = MonitorHistory(fileURL: folder.appendingPathComponent("monitor.jsonl"))
            try history.note(day(start.addingTimeInterval(86_400), 88), calendar: calendar)
            let file = try FileHandle(forWritingTo: history.fileURL)
            try file.seekToEnd()
            try file.write(contentsOf: Data("{\"date\":\n".utf8))
            try file.close()
            try history.note(day(start, 90), calendar: calendar)
            try history.note(day(start.addingTimeInterval(900 * 86_400), 1), calendar: calendar)
            #expect(try history.days(until: start.addingTimeInterval(2 * 86_400)).map(\.capacity) == [90, 88])
        }
    }

    @Test func neverWritesThroughALink() throws {
        try withTemporaryDirectory { folder in
            let target = folder.appendingPathComponent("outro")
            try Data("intacto".utf8).write(to: target)
            let link = folder.appendingPathComponent("monitor.jsonl")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            #expect(throws: HistoryStoreError.self) { try MonitorHistory(fileURL: link).note(day(start, 90)) }
            #expect(try Data(contentsOf: target) == Data("intacto".utf8))
        }
    }
}
