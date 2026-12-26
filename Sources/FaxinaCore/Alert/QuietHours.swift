import Foundation

/// A part of the day without notifications, by the clock on the wall: it follows the time
/// zone and may go past midnight.
public struct QuietHours: Codable, Sendable, Equatable {
    public var isOn = true
    /// In minutes since midnight.
    public var from = 22 * 60
    public var to = 8 * 60

    public init() {}

    /// The same time at both ends is no time at all.
    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        guard isOn, from != to else { return false }
        return from < to ? (from..<to).contains(minute) : minute >= from || minute < to
    }
}
