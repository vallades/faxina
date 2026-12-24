import AppKit
import FaxinaUI
import SwiftUI

@main
struct FaxinaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Faxina", id: "main") {
            RootView(state: delegate.state)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state: AppState

    override init() {
        // As the command line: never clean as the administrator.
        if getuid() == 0 || geteuid() == 0 {
            FileHandle.standardError.write(Data("Não rode a Faxina como administrador.\n".utf8))
            exit(1)
        }
        state = AppState()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Also when started straight from the build folder, without a bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// Closing the window during a cleaning leaves the app running; the Dock
    /// and the Window menu bring the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !state.isActing
    }

    /// Quitting during a removal would leave a folder half removed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state.isActing else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = state.files.isMoving ? "Ainda há arquivos sendo movidos." : "A limpeza ainda está rodando."
        alert.informativeText =
            state.files.isMoving
            ? "Se sair agora, os que faltam ficam onde estão."
            : "Sair agora pode deixar uma pasta removida pela metade."
        alert.addButton(withTitle: "Continuar")
        alert.addButton(withTitle: "Sair assim mesmo")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
