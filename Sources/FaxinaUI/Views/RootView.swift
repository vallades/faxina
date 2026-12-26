import FaxinaCore
import SwiftUI

/// The window: the first run screen, or the sidebar and the chosen screen.
public struct RootView: View {
    let state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            Backdrop(tone: state.showingOnboarding ? .purple : state.section.tone)
            if state.showingOnboarding {
                OnboardingView(state: state)
            } else {
                HStack(spacing: 0) {
                    Sidebar(state: state)
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .frame(minWidth: 940, minHeight: 640)
        .task {
            // Again now and then: the window may stay open for days.
            while !Task.isCancelled {
                await state.battery.noteToday()
                try? await Task.sleep(for: .seconds(1800), tolerance: .seconds(300))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch state.section {
        case .home: HomeView(state: state)
        case .smartScan: SmartScanView(state: state)
        case .projects: CleanupView(state: state)
        case .tools: ToolsView(state: state)
        case .junk: JunkView(state: state)
        case .trash: TrashView(state: state)
        case .downloads: DownloadsView(state: state)
        case .largeFiles: LargeFilesView(state: state)
        case .duplicates: DuplicatesView(state: state)
        case .diskMap: DiskMapView(state: state)
        case .live: LiveView(state: state)
        case .battery: BatteryView(state: state)
        case .network: NetworkView(state: state)
        case .history: HistoryView(model: state.history)
        case .settings: SettingsView(state: state)
        }
    }
}
