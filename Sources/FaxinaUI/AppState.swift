import Observation
import SwiftUI

/// The models shared by the screens.
@MainActor @Observable
public final class AppState {
    public let cleanup: CleanupModel
    public let files: LargeFilesModel
    public let duplicates: DuplicatesModel
    public let settings: SettingsModel
    public let history: HistoryModel
    /// Something is being removed: not the time to quit or to change protections.
    public var isActing: Bool { cleanup.isCleaning || isMovingFiles }
    public var isMovingFiles: Bool { files.isMoving || duplicates.isMoving }
    var section: Screen = .projects
    /// The first run screen, also reachable from the settings.
    var showingOnboarding = false

    public init(environment: AppEnvironment = .live) {
        cleanup = CleanupModel(environment: environment)
        files = LargeFilesModel(environment: environment)
        duplicates = DuplicatesModel(environment: environment)
        settings = SettingsModel(environment: environment)
        history = HistoryModel(environment: environment)
        // Results from before a change of folders or protections are stale.
        settings.onChange = { [cleanup, files, duplicates] in
            cleanup.reset()
            files.reset()
            duplicates.reset()
        }
        settings.isLocked = { [cleanup, files, duplicates] in
            cleanup.isCleaning || files.isMoving || duplicates.isMoving
        }
        cleanup.isBlocked = { [weak files, weak duplicates] in
            files?.isMoving == true || duplicates?.isMoving == true
        }
        files.isBlocked = { [weak cleanup, weak duplicates] in
            cleanup?.isCleaning == true || duplicates?.isMoving == true
        }
        duplicates.isBlocked = { [weak cleanup, weak files] in
            cleanup?.isCleaning == true || files?.isMoving == true
        }
        files.onMoved = { [weak files, weak duplicates] gone, stayed in
            files?.noteCopies(gone: gone, stayed: stayed)
            duplicates?.note(gone: gone, stayed: stayed)
        }
        duplicates.onMoved = { [weak files, weak duplicates] gone, stayed in
            duplicates?.noteCopies(gone: gone, stayed: stayed)
            files?.note(gone: gone, stayed: stayed)
        }
        settings.load()
        showingOnboarding = settings.needsOnboarding
    }
}

/// The screens that work today. The others are listed in the sidebar, disabled.
enum Screen: String, CaseIterable {
    case projects, largeFiles, duplicates, history, settings
}
