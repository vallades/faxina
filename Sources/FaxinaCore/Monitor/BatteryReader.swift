import Foundation
import IOKit.ps

/// The charge now.
public struct BatteryCharge: Sendable, Equatable {
    /// As macOS shows it, from 0 to 100.
    public var percent: Int
    public var isCharging: Bool
    public var isPluggedIn: Bool
    /// Until empty, or until full while charging. `nil` while macOS is still estimating.
    public var minutesLeft: Int?

    public init(percent: Int, isCharging: Bool, isPluggedIn: Bool, minutesLeft: Int?) {
        self.percent = percent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.minutesLeft = minutesLeft
    }
}

/// How worn the battery is. Each value is `nil` when macOS does not say.
public struct BatteryHealth: Sendable, Equatable {
    public enum Condition: Sendable, Equatable { case normal, service }

    /// In percent of what it held when new.
    public var capacity: Int?
    public var cycles: Int?
    public var condition: Condition?

    public init(capacity: Int?, cycles: Int?, condition: Condition?) {
        self.capacity = capacity
        self.cycles = cycles
        self.condition = condition
    }
}

/// Only reads.
public enum BatteryReader {
    /// `nil` on a Mac without a battery.
    public static func charge() -> BatteryCharge? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        return sources.lazy
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .compactMap(charge).first
    }

    /// `nil` for what is not the battery of the Mac, such as the one of a UPS.
    static func charge(_ source: [String: Any]) -> BatteryCharge? {
        guard source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            source[kIOPSIsPresentKey] as? Bool != false,
            let now = source[kIOPSCurrentCapacityKey] as? Int, let full = source[kIOPSMaxCapacityKey] as? Int,
            full > 0
        else { return nil }
        let isCharging = source[kIOPSIsChargingKey] as? Bool == true
        let isPluggedIn = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        // On the charger and not charging, there is no time to tell.
        let key = isCharging ? kIOPSTimeToFullChargeKey : isPluggedIn ? nil : kIOPSTimeToEmptyKey
        let minutes = key.flatMap { source[$0] as? Int }
        return BatteryCharge(
            percent: min(max(Int((Double(now) / Double(full) * 100).rounded()), 0), 100), isCharging: isCharging,
            isPluggedIn: isPluggedIn, minutesLeft: minutes.flatMap { $0 > 0 ? $0 : nil })
    }

    /// Takes more than a second: the capacity that macOS shows is only told by this program.
    public static func health() -> BatteryHealth? {
        let output = try? ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/sbin/system_profiler"),
            arguments: ["SPPowerDataType", "-json"], environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
            timeout: 20)
        guard let output, output.status == 0 else { return nil }
        return health(in: output.stdout)
    }

    static func health(in report: Data) -> BatteryHealth? {
        let root = (try? JSONSerialization.jsonObject(with: report)) as? [String: Any]
        guard let sections = root?["SPPowerDataType"] as? [[String: Any]],
            let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return nil }
        let health = BatteryHealth(
            capacity: number(info["sppower_battery_health_maximum_capacity"]).flatMap { 1...100 ~= $0 ? $0 : nil },
            cycles: number(info["sppower_battery_cycle_count"]).flatMap { $0 >= 0 ? $0 : nil },
            condition: (info["sppower_battery_health"] as? String).flatMap(condition))
        return health == BatteryHealth(capacity: nil, cycles: nil, condition: nil) ? nil : health
    }

    /// A number, or the same as text: "84" or "84%".
    private static func number(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text.replacingOccurrences(of: "%", with: "")) }
        return value as? Int
    }

    /// The words of the report, which are not those of the System Settings.
    private static func condition(_ word: String) -> BatteryHealth.Condition? {
        switch word {
        case "Good": .normal
        case "Fair", "Poor", "Check Battery": .service
        default: nil
        }
    }
}
