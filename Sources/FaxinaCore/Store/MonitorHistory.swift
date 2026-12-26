import Foundation

/// The battery and the disk on one day. Nothing about what the person does or has open.
public struct MonitorDay: Codable, Sendable, Equatable {
    public var date: Date
    /// In percent of what the battery held when new. `nil` when macOS does not say.
    public var capacity: Int?
    public var cycles: Int?
    public var free: Int64?
    public var total: Int64?

    public init(date: Date, capacity: Int?, cycles: Int?, free: Int64?, total: Int64?) {
        self.date = date
        self.capacity = capacity
        self.cycles = cycles
        self.free = free
        self.total = total
    }
}

/// One line per day in which Faxina was open. Only on this Mac.
public struct MonitorHistory: Sendable {
    public let fileURL: URL
    private var file: HistoryFile<MonitorDay> { HistoryFile(fileURL: fileURL) }

    /// Defaults to `~/.faxina/monitor.jsonl`.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/monitor.jsonl")
    }

    /// Oldest first. Damaged lines are skipped, and so are those from the future, left by
    /// a clock that was wrong.
    public func days(until now: Date = Date()) throws -> [MonitorDay] {
        try file.entries().filter { $0.date <= now }.sorted { $0.date < $1.date }
    }

    /// Does nothing when the day is there already.
    public func note(_ day: MonitorDay, calendar: Calendar = .current) throws {
        guard try !hasNoted(day.date, calendar: calendar) else { return }
        try file.append(day)
    }

    public func hasNoted(_ date: Date, calendar: Calendar = .current) throws -> Bool {
        try file.entries().contains { calendar.isDate($0.date, inSameDayAs: date) }
    }
}
