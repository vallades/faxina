import Foundation

public enum AlertKind: String, Sendable, CaseIterable {
    case disk, memory, battery, trash

    /// The others can wait for the person to open Faxina.
    public var isUrgent: Bool { self == .disk || self == .memory }
}

/// What is known now. `nil` is not known: it neither raises an alert nor ends one.
public struct AlertReadings: Sendable, Equatable {
    public var space: DiskSpace?
    public var pressure: MemoryUse.Pressure?
    /// Of the battery, in percent of what it held when new.
    public var capacity: Int?
    public var trash: TrashReading?

    public init(
        space: DiskSpace? = nil, pressure: MemoryUse.Pressure? = nil, capacity: Int? = nil, trash: TrashReading? = nil
    ) {
        self.space = space
        self.pressure = pressure
        self.capacity = capacity
        self.trash = trash
    }
}

public struct TrashReading: Sendable, Equatable {
    public var size: Int64
    /// Part of it could not be read: there may be more, never less.
    public var isPartial: Bool

    public init(size: Int64, isPartial: Bool = false) {
        self.size = size
        self.isPartial = isPartial
    }
}

/// What the person chose.
public struct AlertLimits: Codable, Sendable, Equatable {
    public var disk = true
    public var memory = true
    public var battery = true
    public var trash = true
    /// Free space below which the disk is almost full. `nil`: by the size of the disk.
    public var diskFree: Int64?
    public var trashSize: Int64 = 5_000_000_000

    public init() {}

    public subscript(kind: AlertKind) -> Bool {
        get {
            switch kind {
            case .disk: disk
            case .memory: memory
            case .battery: battery
            case .trash: trash
            }
        }
        set {
            switch kind {
            case .disk: disk = newValue
            case .memory: memory = newValue
            case .battery: battery = newValue
            case .trash: trash = newValue
            }
        }
    }

    /// A tenth of the disk, and no more than 50 GB.
    public func diskFree(of total: Int64) -> Int64 { diskFree ?? min(total / 10, 50_000_000_000) }
}

/// A problem that has not ended. Dismissed, it stays here, so that it is not raised again.
public struct ActiveAlert: Codable, Sendable, Equatable {
    public var since: Date
    public var dismissed: Date?
    /// The free space when the alert of the disk was dismissed.
    public var freeWhenDismissed: Int64?
    /// When a notification was sent about it.
    public var told: Date?

    public init(since: Date, dismissed: Date? = nil, freeWhenDismissed: Int64? = nil) {
        self.since = since
        self.dismissed = dismissed
        self.freeWhenDismissed = freeWhenDismissed
    }
}

public struct AlertBook: Sendable, Equatable {
    /// At most one of each kind.
    public var alerts: [AlertKind: ActiveAlert]
    /// The last notification about each kind, which outlives the alert.
    public var told: [AlertKind: Date]
    /// For how long the memory has been under pressure, or free of it. Never written.
    var memory: Streak?

    struct Streak: Sendable, Equatable {
        var isHigh: Bool
        var since: Date
        var last: Date
    }

    public init(alerts: [AlertKind: ActiveAlert] = [:], told: [AlertKind: Date] = [:]) {
        self.alerts = alerts
        self.told = told
    }

    /// Those still to be seen.
    public var visible: [AlertKind] {
        AlertKind.allCases.filter { alerts[$0].map { $0.dismissed == nil } ?? false }
    }
}

/// Decides, and does nothing else: no clock, no disk.
public enum AlertRules {
    static let capacity = 80
    /// Pressure comes and goes by itself in less than this.
    static let memoryWait: TimeInterval = 5 * 60
    /// Longer than this between two readings, the Mac slept or Faxina was closed: nobody
    /// knows what happened in between.
    static let longestGap: TimeInterval = 3 * 60

    public static func next(
        _ book: AlertBook, _ readings: AlertReadings, _ limits: AlertLimits, now: Date
    ) -> AlertBook {
        var next = book
        next.memory = streak(book.memory, readings.pressure, now: now)
        for kind in AlertKind.allCases {
            guard limits[kind] else {
                next.alerts[kind] = nil
                continue
            }
            // Left by a clock that was ahead.
            if let since = next.alerts[kind]?.since, since > now { next.alerts[kind]?.since = now }
            switch verdict(kind, readings, limits, next.memory, now: now) {
            case .problem: if next.alerts[kind] == nil { next.alerts[kind] = ActiveAlert(since: now) }
            case .over: next.alerts[kind] = nil
            case .unchanged: break
            }
        }
        // Dismissed while the space was not known.
        if let alert = next.alerts[.disk], alert.dismissed != nil, alert.freeWhenDismissed == nil {
            next.alerts[.disk]?.freeWhenDismissed = readings.space?.free
        }
        // Much worse than what was dismissed.
        if let before = next.alerts[.disk]?.freeWhenDismissed, let free = readings.space?.free, free < before / 2 {
            next.alerts[.disk] = ActiveAlert(since: now)
        }
        return next
    }

    public static func dismiss(
        _ kind: AlertKind, in book: AlertBook, _ readings: AlertReadings, now: Date
    ) -> AlertBook {
        guard book.alerts[kind] != nil else { return book }
        var next = book
        next.alerts[kind]?.dismissed = now
        if kind == .disk { next.alerts[kind]?.freeWhenDismissed = readings.space?.free }
        return next
    }

    /// A book from the last time Faxina was open. Pressure on the memory does not outlast
    /// that time, unless it was dismissed: then it still counts as the same one.
    public static func reopened(_ book: AlertBook) -> AlertBook {
        var next = AlertBook(alerts: book.alerts, told: book.told)
        if next.alerts[.memory]?.dismissed == nil { next.alerts[.memory] = nil }
        return next
    }

    /// Worth a notification now: urgent, not told yet, and with a day since the last one
    /// about the same thing.
    public static func untold(_ book: AlertBook, now: Date) -> [AlertKind] {
        book.visible.filter { kind in
            guard kind.isUrgent, book.alerts[kind]?.told == nil else { return false }
            // The alert stays for some minutes after the pressure is gone, or after the Mac
            // slept. That is not enough to interrupt someone.
            if kind == .memory {
                guard let streak = book.memory, streak.isHigh, streak.last.timeIntervalSince(streak.since) >= memoryWait
                else { return false }
            }
            // One from the future was left by a clock that was ahead.
            guard let last = book.told[kind], last <= now else { return true }
            return now.timeIntervalSince(last) >= 86_400
        }
    }

    /// Not `sent`: the person was looking at them, and nothing was used of the one a day.
    public static func markTold(
        _ kinds: [AlertKind], in book: AlertBook, sent: Bool = true, now: Date
    ) -> AlertBook {
        var next = book
        for kind in kinds {
            next.alerts[kind]?.told = now
            if sent { next.told[kind] = now }
        }
        return next
    }

    private enum Verdict {
        case problem, over
        /// Not known, or between the two limits: a value that swings around one of them
        /// would raise the same alert again and again.
        case unchanged
    }

    private static func verdict(
        _ kind: AlertKind, _ readings: AlertReadings, _ limits: AlertLimits, _ memory: AlertBook.Streak?, now: Date
    ) -> Verdict {
        switch kind {
        case .disk:
            guard let space = readings.space, space.total > 0 else { return .unchanged }
            let limit = limits.diskFree(of: space.total)
            return space.free < limit ? .problem : space.free >= limit + limit / 10 ? .over : .unchanged
        case .memory:
            guard let memory, memory.last.timeIntervalSince(memory.since) >= memoryWait else { return .unchanged }
            return memory.isHigh ? .problem : .over
        case .battery:
            guard let value = readings.capacity else { return .unchanged }
            // The number macOS gives goes up and down by one or two.
            return value < capacity ? .problem : value >= capacity + 3 ? .over : .unchanged
        case .trash:
            guard let trash = readings.trash else { return .unchanged }
            if trash.size > limits.trashSize { return .problem }
            return trash.size <= limits.trashSize - limits.trashSize / 10 && !trash.isPartial ? .over : .unchanged
        }
    }

    private static func streak(
        _ streak: AlertBook.Streak?, _ pressure: MemoryUse.Pressure?, now: Date
    ) -> AlertBook.Streak? {
        // One reading missing is only a gap.
        guard let pressure else { return streak }
        let isHigh = pressure != .normal
        guard var streak, streak.isHigh == isHigh,
            (0...longestGap).contains(now.timeIntervalSince(streak.last))
        else { return AlertBook.Streak(isHigh: isHigh, since: now, last: now) }
        streak.last = now
        return streak
    }
}
