import FaxinaCore
import Foundation
import UserNotifications

/// A notification of macOS. It may show up on the locked screen: only fixed texts, with no
/// name of an app, a file or a folder.
struct Notice: Sendable, Equatable {
    /// Another one with the same identifier takes the place of the first.
    var id: String
    var title: String
    var body: String
}

/// The only part that talks to the notifications of macOS, replaceable in tests.
public struct Notifier: Sendable {
    public enum Status: Sendable, Equatable {
        case notAsked, allowed, denied
        /// Faxina is running without an app around it, as in the build folder.
        case unavailable
    }

    var status: @Sendable () async -> Status
    /// Asks the person, only the first time. Afterwards macOS repeats the answer.
    var ask: @Sendable () async throws -> Bool
    var send: @Sendable (Notice) async throws -> Void
    var withdraw: @Sendable ([String]) -> Void

    init(
        status: @escaping @Sendable () async -> Status, ask: @escaping @Sendable () async throws -> Bool,
        send: @escaping @Sendable (Notice) async throws -> Void, withdraw: @escaping @Sendable ([String]) -> Void
    ) {
        self.status = status
        self.ask = ask
        self.send = send
        self.withdraw = withdraw
    }

    public static let testID = "teste"

    /// Without a bundle, only asking for the center ends the program.
    public static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    public static let live = Notifier(
        status: {
            guard isAvailable else { return .unavailable }
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: return .notAsked
            case .denied: return .denied
            default: return .allowed
            }
        },
        ask: {
            guard isAvailable else { return false }
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        },
        send: { notice in
            guard isAvailable else { return }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
        },
        withdraw: { ids in
            guard isAvailable else { return }
            // One just accepted may still be on its way.
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        })

    /// With the window in front, the alert is already in the sidebar: it only goes to the
    /// list, for whoever left the Mac like that.
    public static func presentation(of id: String, isSeen: Bool) -> UNNotificationPresentationOptions {
        isSeen && id != testID ? [.list] : [.banner, .list]
    }
}

/// What the person chose about notifications. Only the app uses it.
public struct NoticeSettings: Codable, Sendable, Equatable {
    public var isOn = false
    public var quiet = QuietHours()

    public init() {}
}

public struct NoticePreference: Sendable {
    public var load: @Sendable () -> NoticeSettings
    public var save: @Sendable (NoticeSettings) -> Void

    public init(load: @escaping @Sendable () -> NoticeSettings, save: @escaping @Sendable (NoticeSettings) -> Void) {
        self.load = load
        self.save = save
    }

    private static let key = "notices"
    public static let live = NoticePreference(
        load: {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(NoticeSettings.self, from: $0) }
                ?? NoticeSettings()
        },
        save: { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key) })
}
