import Foundation
import Testing

@testable import FaxinaCore

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let gb: Int64 = 1_000_000_000

/// A Mac whose readings and clock are made up.
private struct Fake {
    var book = AlertBook()
    var limits = AlertLimits()
    var now = start

    mutating func see(_ readings: AlertReadings, after seconds: TimeInterval = 60) {
        now += seconds
        book = AlertRules.next(book, readings, limits, now: now)
    }
    mutating func free(_ gigabytes: Int64, of total: Int64 = 1000) {
        see(AlertReadings(space: DiskSpace(total: total * gb, free: gigabytes * gb)))
    }
    mutating func pressure(_ pressure: MemoryUse.Pressure?, minutes: Int) {
        for _ in 0..<minutes { see(AlertReadings(pressure: pressure)) }
    }
    mutating func dismiss(_ kind: AlertKind, _ readings: AlertReadings = AlertReadings()) {
        book = AlertRules.dismiss(kind, in: book, readings, now: now)
    }
}

@Suite struct AlertRulesTests {
    @Test func theLimitOfTheDiskFollowsItsSize() {
        let limits = AlertLimits()
        #expect(limits.diskFree(of: 250 * gb) == 25 * gb)
        #expect(limits.diskFree(of: 4000 * gb) == 50 * gb)
        var chosen = limits
        chosen.diskFree = 100 * gb
        #expect(chosen.diskFree(of: 250 * gb) == 100 * gb)
    }

    @Test func aDiskAroundTheLimitRaisesOneAlert() throws {
        var mac = Fake()
        mac.free(50)
        #expect(mac.book.visible.isEmpty)
        mac.free(49)
        #expect(mac.book.visible == [.disk])
        let since = try #require(mac.book.alerts[.disk]?.since)
        for free: Int64 in [51, 49, 54, 48] { mac.free(free) }
        #expect(mac.book.alerts[.disk]?.since == since)
        mac.free(55)
        #expect(mac.book.alerts.isEmpty)
    }

    @Test func aDismissedDiskComesBackOnlyWhenWorseOrNew() {
        var mac = Fake()
        mac.free(40)
        mac.dismiss(.disk, AlertReadings(space: DiskSpace(total: 1000 * gb, free: 40 * gb)))
        for free: Int64 in [40, 30, 52, 45, 20] { mac.free(free) }
        #expect(mac.book.visible.isEmpty && mac.book.alerts[.disk] != nil)
        mac.free(19)
        #expect(mac.book.visible == [.disk])
        mac.dismiss(.disk, AlertReadings(space: DiskSpace(total: 1000 * gb, free: 0)))
        for _ in 0..<5 { mac.free(0) }
        #expect(mac.book.visible.isEmpty)
        // It passed and happened again.
        mac.free(60)
        mac.free(40)
        #expect(mac.book.visible == [.disk])
    }

    @Test func memoryNeedsFiveMinutesInARow() {
        var mac = Fake()
        mac.pressure(.high, minutes: 5)
        mac.pressure(.normal, minutes: 1)
        mac.pressure(.critical, minutes: 5)
        #expect(mac.book.visible.isEmpty)
        mac.pressure(.high, minutes: 1)
        #expect(mac.book.visible == [.memory])
        mac.pressure(.normal, minutes: 5)
        #expect(mac.book.visible == [.memory])
        mac.pressure(.normal, minutes: 1)
        #expect(mac.book.visible.isEmpty)
    }

    @Test func timeAsleepDoesNotCountAsPressure() {
        var mac = Fake()
        mac.pressure(.high, minutes: 2)
        mac.see(AlertReadings(pressure: .high), after: 8 * 3600)
        #expect(mac.book.visible.isEmpty)
        mac.pressure(.high, minutes: 5)
        #expect(mac.book.visible == [.memory])
    }

    @Test func aClockSetBackNeitherRaisesNorLeavesTheFuture() {
        var mac = Fake()
        mac.free(10)
        mac.pressure(.high, minutes: 4)
        mac.now -= 86_400
        mac.pressure(.high, minutes: 1)
        #expect(mac.book.visible == [.disk])
        #expect(mac.book.alerts[.disk]?.since == mac.now)
        mac.pressure(.high, minutes: 5)
        #expect(mac.book.visible == [.disk, .memory])
    }

    @Test func whatIsNotKnownChangesNothing() {
        var mac = Fake()
        mac.see(AlertReadings())
        #expect(mac.book.alerts.isEmpty)
        mac.see(AlertReadings(
            space: DiskSpace(total: 100 * gb, free: 1), capacity: 70, trash: TrashReading(size: 9 * gb)))
        #expect(mac.book.visible == [.disk, .battery, .trash])
        let before = mac.book.alerts
        for _ in 0..<10 { mac.see(AlertReadings()) }
        #expect(mac.book.alerts == before)
        mac.see(AlertReadings(space: DiskSpace(total: 0, free: 0)))
        #expect(mac.book.alerts == before)
    }

    @Test func oneMissingReadingDoesNotStartTheMemoryOver() {
        var mac = Fake()
        mac.pressure(.high, minutes: 3)
        mac.pressure(nil, minutes: 1)
        mac.pressure(.high, minutes: 2)
        #expect(mac.book.visible == [.memory])
    }

    @Test func theBatteryIsToldOnce() {
        var mac = Fake()
        for capacity in [80, 79, 81, 79, 82] { mac.see(AlertReadings(capacity: capacity)) }
        #expect(mac.book.visible == [.battery])
        mac.dismiss(.battery)
        for capacity in [79, 81, 60] { mac.see(AlertReadings(capacity: capacity)) }
        #expect(mac.book.visible.isEmpty)
        // Another battery.
        mac.see(AlertReadings(capacity: 100))
        #expect(mac.book.alerts.isEmpty)
    }

    @Test func aTrashReadInPartMayRaiseAndNeverEnds() {
        var mac = Fake()
        mac.see(AlertReadings(trash: TrashReading(size: 5 * gb)))
        #expect(mac.book.visible.isEmpty)
        mac.see(AlertReadings(trash: TrashReading(size: 6 * gb, isPartial: true)))
        #expect(mac.book.visible == [.trash])
        mac.see(AlertReadings(trash: TrashReading(size: 0, isPartial: true)))
        #expect(mac.book.visible == [.trash])
        mac.see(AlertReadings(trash: TrashReading(size: 0)))
        #expect(mac.book.visible.isEmpty)
    }

    @Test func anAlertTurnedOffGoesAway() {
        var mac = Fake()
        mac.free(1)
        mac.limits.disk = false
        mac.free(1)
        #expect(mac.book.alerts.isEmpty)
    }

    @Test func reopeningKeepsWhatWasDismissed() {
        var mac = Fake()
        mac.free(40)
        mac.dismiss(.disk, AlertReadings(space: DiskSpace(total: 1000 * gb, free: 40 * gb)))
        mac.pressure(.high, minutes: 6)
        #expect(mac.book.visible == [.memory])
        #expect(AlertRules.reopened(mac.book).alerts.keys.sorted { $0.rawValue < $1.rawValue } == [.disk])
        mac.dismiss(.memory)
        mac.book = AlertRules.reopened(mac.book)
        mac.free(40)
        mac.pressure(.high, minutes: 10)
        #expect(mac.book.visible.isEmpty)
    }

    @Test func aDiskDismissedWithoutKnowingTheSpaceStillComesBack() {
        var mac = Fake()
        mac.free(40)
        mac.dismiss(.disk)
        mac.see(AlertReadings())
        mac.free(40)
        #expect(mac.book.visible.isEmpty)
        mac.free(19)
        #expect(mac.book.visible == [.disk])
    }

    @Test func dismissingWhatIsNotThereDoesNothing() {
        var mac = Fake()
        mac.dismiss(.disk)
        #expect(mac.book == AlertBook())
    }

    /// The alert waits some minutes to end. A notification must not.
    @Test func pressureThatMayBeOverIsNotTold() {
        var mac = Fake()
        mac.pressure(.high, minutes: 7)
        #expect(mac.book.visible == [.memory] && AlertRules.untold(mac.book, now: mac.now) == [.memory])
        var other = mac
        other.pressure(.normal, minutes: 1)
        #expect(other.book.visible == [.memory] && AlertRules.untold(other.book, now: other.now).isEmpty)
        // It slept: high right after waking up is not five minutes of it.
        mac.see(AlertReadings(pressure: .high), after: 8 * 3600)
        #expect(mac.book.visible == [.memory] && AlertRules.untold(mac.book, now: mac.now).isEmpty)
        mac.pressure(.high, minutes: 5)
        #expect(AlertRules.untold(mac.book, now: mac.now) == [.memory])
    }
}

@Suite struct QuietHoursTests {
    private func date(_ hour: Int, _ minute: Int = 0, _ calendar: Calendar = .current) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: hour, minute: minute)))
    }

    @Test func goPastMidnight() throws {
        let quiet = QuietHours()
        for (hour, minute, expected) in [(21, 59, false), (22, 0, true), (0, 0, true), (7, 59, true), (8, 0, false)] {
            #expect(quiet.contains(try date(hour, minute)) == expected, "\(hour):\(minute)")
        }
    }

    @Test func mayBeInTheMiddleOfTheDayOrNever() throws {
        var quiet = QuietHours()
        quiet.from = 12 * 60
        quiet.to = 14 * 60
        #expect(try [13, 14, 23].map { try quiet.contains(date($0)) } == [true, false, false])
        quiet.to = quiet.from
        #expect(!quiet.contains(try date(12)))
        quiet = QuietHours()
        quiet.isOn = false
        #expect(!quiet.contains(try date(23)))
    }

    @Test func followTheTimeZone() throws {
        var here = Calendar(identifier: .gregorian), there = here
        here.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        there.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let noon = try date(12, 0, here)
        #expect(!QuietHours().contains(noon, calendar: here) && QuietHours().contains(noon, calendar: there))
    }
}

@Suite struct ScanScheduleTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
    }

    /// Mondays at 10, since Monday, March 2nd, at noon.
    private func schedule() throws -> ScanSchedule {
        var schedule = ScanSchedule()
        schedule.isOn = true
        schedule.since = try date(3, 2, 12)
        return schedule
    }

    @Test func onceAWeekAtTheChosenTime() throws {
        var schedule = try schedule()
        #expect(!schedule.isDue(try date(3, 2, 12, 1), calendar: calendar))
        #expect(!schedule.isDue(try date(3, 9, 9, 59), calendar: calendar))
        #expect(schedule.isDue(try date(3, 9, 10, 1), calendar: calendar))
        #expect(schedule.isDue(try date(3, 30, 23), calendar: calendar))
        #expect(schedule.next(after: try date(3, 2, 12), calendar: calendar) == (try date(3, 9, 10)))
        schedule.since = try date(3, 30, 23)
        #expect(!schedule.isDue(try date(4, 1, 12), calendar: calendar))
        schedule.isOn = false
        #expect(!schedule.isDue(try date(5, 1, 12), calendar: calendar))
        #expect(schedule.next(after: try date(5, 1, 12), calendar: calendar) == nil)
    }

    @Test func everyDay() throws {
        var schedule = try schedule()
        schedule.isDaily = true
        #expect(!schedule.isDue(try date(3, 3, 9), calendar: calendar))
        #expect(schedule.isDue(try date(3, 3, 10, 1), calendar: calendar))
    }

    /// On March 8th, 2026, two o'clock does not exist in New York. On November 1st, one
    /// o'clock comes twice.
    @Test func whenTheClocksChange() throws {
        var schedule = try schedule()
        schedule.isDaily = true
        schedule.time = 2 * 60
        schedule.since = try date(3, 7, 12)
        #expect(!schedule.isDue(try date(3, 8, 1, 59), calendar: calendar))
        #expect(schedule.isDue(try date(3, 8, 3, 1), calendar: calendar))
        schedule.time = 60
        let midnight = try date(11, 1, 0)
        schedule.since = midnight - 3600
        #expect(schedule.isDue(midnight + 3660, calendar: calendar))
        schedule.since = midnight + 3660
        #expect(!schedule.isDue(midnight + 2 * 3600 + 120, calendar: calendar))
        #expect(!schedule.isDue(midnight + 12 * 3600, calendar: calendar))
        #expect(schedule.isDue(try date(11, 2, 1, 1), calendar: calendar))
    }

    @Test func withoutAStartNothingIsOwed() {
        var schedule = ScanSchedule()
        schedule.isOn = true
        #expect(!schedule.isDue(start, calendar: calendar))
    }
}

@Suite struct AlertStoreTests {
    private let folder: URL
    private var store: AlertStore { AlertStore(fileURL: folder.appendingPathComponent("estado/alerts.json")) }
    private let book = AlertBook(alerts: [
        .disk: ActiveAlert(since: start, dismissed: start + 60, freeWhenDismissed: 4_000), .trash: ActiveAlert(since: start),
    ], told: [.memory: start])

    init() throws {
        folder = TestDirectory.base.appendingPathComponent("faxina-alertas-\(UUID().uuidString).noindex")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func remove() { try? FileManager.default.removeItem(at: folder) }

    @Test func writesAndReadsBack() throws {
        defer { remove() }
        #expect(try store.load() == AlertBook())
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        try store.save(book)
        #expect(try store.load() == book)
        try store.save(AlertBook())
        #expect(try store.load() == AlertBook())
        for (url, mode) in [(store.fileURL, 0o600), (store.fileURL.deletingLastPathComponent(), 0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
        }
    }

    @Test(arguments: ["", "{", "[]", #"{"version":2,"alerts":{}}"#, #"{"version":1,"alerts":{"outro":{"since":0}}}"#])
    func refusesWhatItDidNotWrite(_ text: String) throws {
        defer { remove() }
        try store.save(book)
        try Data(text.utf8).write(to: store.fileURL)
        #expect(throws: AlertStoreError.self) { try store.load() }
    }

    @Test func readsAFileFromBeforeTheNotifications() throws {
        defer { remove() }
        try store.save(book)
        try Data(#"{"version":1,"alerts":{"disk":{"since":800000000}}}"#.utf8).write(to: store.fileURL)
        #expect(try store.load() == AlertBook(alerts: [.disk: ActiveAlert(since: start)]))
    }

    @Test func refusesAFileTooLarge() throws {
        defer { remove() }
        try store.save(book)
        try Data(repeating: UInt8(ascii: " "), count: 70_000).write(to: store.fileURL)
        #expect(throws: AlertStoreError.self) { try store.load() }
    }

    @Test func neverFollowsALink() throws {
        defer { remove() }
        let manager = FileManager.default
        let other = folder.appendingPathComponent("outro.json")
        try store.save(book)
        let written = try Data(contentsOf: store.fileURL)
        try manager.moveItem(at: store.fileURL, to: other)

        try manager.createSymbolicLink(at: store.fileURL, withDestinationURL: other)
        #expect(throws: AlertStoreError.self) { try store.load() }
        #expect(throws: AlertStoreError.self) { try store.save(AlertBook()) }

        try manager.removeItem(at: store.fileURL)
        try manager.linkItem(at: other, to: store.fileURL)
        #expect(throws: AlertStoreError.self) { try store.load() }
        #expect(throws: AlertStoreError.self) { try store.save(AlertBook()) }
        #expect(try Data(contentsOf: other) == written)

        let folderLink = AlertStore(fileURL: folder.appendingPathComponent("atalho/alerts.json"))
        try manager.createSymbolicLink(
            at: folderLink.fileURL.deletingLastPathComponent(), withDestinationURL: folder)
        #expect(throws: AlertStoreError.self) { try folderLink.save(book) }
        #expect(!manager.fileExists(atPath: folder.appendingPathComponent("alerts.json").path))
    }

    @Test func aPipeDoesNotHangIt() throws {
        defer { remove() }
        try store.save(book)
        try FileManager.default.removeItem(at: store.fileURL)
        try #require(mkfifo(store.fileURL.path, 0o600) == 0)
        #expect(throws: AlertStoreError.self) { try store.load() }
        #expect(throws: AlertStoreError.self) { try store.save(book) }
    }

    @Test func holdsNoNames() throws {
        defer { remove() }
        try store.save(book)
        let text = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        let words = Set(text.matches(of: /"([^"]+)"/).map { String($0.output.1) })
        #expect(words == ["version", "alerts", "disk", "memory", "trash", "since", "dismissed", "freeWhenDismissed", "told"])
    }
}
