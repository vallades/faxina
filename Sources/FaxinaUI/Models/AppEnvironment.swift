import FaxinaCore
import Foundation

/// What the app reaches outside itself, replaceable in tests.
public struct AppEnvironment: Sendable {
    public var scanConfig: @Sendable () throws -> Config
    /// Read again at the moment of acting, never remembered from the scan.
    public var applyConfig: @Sendable () throws -> Config
    public var plans: PlanStore
    public var history: HistoryStore
    public var remover: Remover
    public var loadSettings: @Sendable () throws -> UserSettings
    public var saveSettings: @Sendable (_ new: UserSettings, _ previous: UserSettings) throws -> Void

    public init(
        scanConfig: @escaping @Sendable () throws -> Config,
        applyConfig: @escaping @Sendable () throws -> Config,
        plans: PlanStore,
        history: HistoryStore,
        remover: Remover,
        loadSettings: @escaping @Sendable () throws -> UserSettings,
        saveSettings: @escaping @Sendable (UserSettings, UserSettings) throws -> Void
    ) {
        self.scanConfig = scanConfig
        self.applyConfig = applyConfig
        self.plans = plans
        self.history = history
        self.remover = remover
        self.loadSettings = loadSettings
        self.saveSettings = saveSettings
    }

    /// The user's own configuration, history and Trash, as the command line uses them.
    public static let live = AppEnvironment(
        scanConfig: { try ConfigStore.load() },
        applyConfig: { try ConfigStore.loadForApply() },
        plans: PlanStore(),
        history: HistoryStore(),
        remover: Remover(),
        loadSettings: { try ConfigStore.userSettings() },
        saveSettings: { try ConfigStore.saveUserSettings($0, replacing: $1) })
}

/// Errors quote file names and keys from the configuration: filtered like them.
func message(for error: any Error) -> String {
    DisplayText.printable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
}
