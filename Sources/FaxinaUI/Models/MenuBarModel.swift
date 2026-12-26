import FaxinaCore
import Foundation
import Observation

/// Whether the icon is in the menu bar. Only the app uses it, so it is not in the file
/// that the command line reads.
public struct MenuBarPreference: Sendable {
    public var load: @Sendable () -> Bool
    public var save: @Sendable (Bool) -> Void

    public init(load: @escaping @Sendable () -> Bool, save: @escaping @Sendable (Bool) -> Void) {
        self.load = load
        self.save = save
    }

    private static let key = "showsMenuBarIcon"
    /// On until someone turns it off.
    public static let live = MenuBarPreference(
        load: { UserDefaults.standard.object(forKey: key) as? Bool ?? true },
        save: { UserDefaults.standard.set($0, forKey: key) })
}

/// Whether the icon is in the menu bar.
@MainActor @Observable
public final class MenuBarModel {
    /// Also changes when the person drags the icon out of the bar.
    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            preference.save(isOn)
            onChange(isOn)
        }
    }
    @ObservationIgnored public var onChange: (Bool) -> Void = { _ in }

    private let preference: MenuBarPreference

    init(environment: AppEnvironment) {
        preference = environment.menuBar
        isOn = preference.load()
    }
}
