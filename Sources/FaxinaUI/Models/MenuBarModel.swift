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

/// The icon in the menu bar, and the little that runs with every window closed.
@MainActor @Observable
public final class MenuBarModel {
    /// Also changes when the person drags the icon out of the bar.
    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            preference.save(isOn)
            follow()
            onChange(isOn)
        }
    }
    @ObservationIgnored public var onChange: (Bool) -> Void = { _ in }

    /// Once a minute: the free space, and the record of the day.
    var refresh: () async -> Void = {}
    var interval = Duration.seconds(60)

    private let preference: MenuBarPreference
    private var isStarted = false
    private var task: Task<Void, Never>?

    init(environment: AppEnvironment) {
        preference = environment.menuBar
        isOn = preference.load()
    }

    public func start() {
        isStarted = true
        follow()
    }

    private func follow() {
        task?.cancel()
        task = nil
        guard isStarted, isOn else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self {
                await refresh()
                // The exact moment does not matter: the Mac may join it with other work.
                try? await Task.sleep(for: interval, tolerance: interval / 6)
            }
        }
    }
}
