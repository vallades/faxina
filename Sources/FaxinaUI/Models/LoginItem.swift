import FaxinaCore
import Foundation
import Observation
import ServiceManagement

/// Faxina in the login items of macOS, replaceable in tests.
public struct LoginItem: Sendable {
    public enum Status: Sendable, Equatable {
        case off, on
        /// Registered, and turned off in the system settings.
        case blocked
    }

    var status: @Sendable () -> Status
    var set: @Sendable (Bool) throws -> Void
    var openSettings: @Sendable () -> Void

    init(
        status: @escaping @Sendable () -> Status, set: @escaping @Sendable (Bool) throws -> Void,
        openSettings: @escaping @Sendable () -> Void
    ) {
        self.status = status
        self.set = set
        self.openSettings = openSettings
    }

    public static let live = LoginItem(
        status: {
            switch SMAppService.mainApp.status {
            case .enabled: .on
            case .requiresApproval: .blocked
            // `notFound` is also what it says of an app that was never registered.
            default: .off
            }
        },
        set: { isOn in
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        },
        openSettings: { SMAppService.openSystemSettingsLoginItems() })
}

/// Shows what macOS says, and not what was asked for.
@MainActor @Observable
public final class LoginItemModel {
    private(set) var status = LoginItem.Status.off
    private(set) var isChanging = false
    /// What was asked for and macOS did not do. The person can still do it by hand.
    private var wanted: Bool?
    var hasFailed: Bool { wanted != nil && !isChanging }

    private let item: LoginItem

    init(environment: AppEnvironment) {
        item = environment.loginItem
    }

    func read() async {
        let read = item.status
        let found = await waiting(for: read)
        if found != status { status = found }
        if let wanted, wanted == (found != .off) { self.wanted = nil }
    }

    func setOn(_ isOn: Bool) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        wanted = isOn
        let set = item.set
        // What counts is what macOS says afterwards.
        _ = await waiting { try? set(isOn) }
        await read()
    }

    func openSettings() { item.openSettings() }
}
