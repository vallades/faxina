import Observation
import SwiftUI

/// The models shared by the screens.
@MainActor @Observable
public final class AppState {
    public let cleanup: CleanupModel
    public let settings: SettingsModel
    public let history: HistoryModel
    var section: Screen = .projects
    /// The first run screen, also reachable from the settings.
    var showingOnboarding = false

    public init(environment: AppEnvironment = .live) {
        cleanup = CleanupModel(environment: environment)
        settings = SettingsModel(environment: environment)
        history = HistoryModel(environment: environment)
        // Results from before a change of folders or protections are stale.
        settings.onChange = { [cleanup] in cleanup.reset() }
        settings.isLocked = { [cleanup] in cleanup.isCleaning }
        settings.load()
        showingOnboarding = settings.needsOnboarding
    }
}

/// The screens that work today. The others are listed in the sidebar, disabled.
enum Screen: String, CaseIterable {
    case projects, history, settings
}
