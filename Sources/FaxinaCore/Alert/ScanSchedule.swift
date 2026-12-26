import Foundation

/// When to look on its own, by the clock on the wall.
public struct ScanSchedule: Codable, Sendable, Equatable {
    public var isOn = false
    public var isDaily = false
    /// 1 is Sunday, as in `Calendar`.
    public var weekday = 2
    /// In minutes since midnight.
    public var time = 10 * 60
    public var onlyPluggedIn = true
    /// When it last looked, or was turned on or changed. Nothing from before it is owed.
    public var since: Date?

    public init() {}

    /// Whether a planned moment has passed since the last time. However many were missed
    /// with the Mac asleep, they are owed only once.
    public func isDue(_ now: Date, calendar: Calendar = .current) -> Bool {
        guard isOn, let since, let planned = moment(from: now, .backward, calendar), planned > since else { return false }
        // The hour that comes twice, when the clocks go back.
        let parts = calendar.dateComponents([.hour, .minute], from: since)
        let sinceTime = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return !(calendar.isDate(since, inSameDayAs: planned) && sinceTime >= time)
    }

    public func next(after now: Date, calendar: Calendar = .current) -> Date? {
        isOn ? moment(from: now, .forward, calendar) : nil
    }

    private func moment(from now: Date, _ direction: Calendar.SearchDirection, _ calendar: Calendar) -> Date? {
        var match = DateComponents(hour: time / 60, minute: time % 60, second: 0)
        if !isDaily { match.weekday = weekday }
        // An hour that does not exist on the day the clocks change is the next one that does.
        return calendar.nextDate(after: now, matching: match, matchingPolicy: .nextTime, direction: direction)
    }
}
