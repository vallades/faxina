import AppKit
import FaxinaUI
import SwiftUI
import UserNotifications

@main
struct FaxinaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Faxina", id: "main") {
            RootView(state: delegate.state).modifier(WindowOpener(state: delegate.state))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        MenuBarExtra(isInserted: Bindable(delegate.state.menuBar).isOn) {
            MenuBarPanel(state: delegate.state)
        } label: {
            // With every window closed, this is the only view left.
            MenuBarLabel(state: delegate.state).modifier(WindowOpener(state: delegate.state))
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarPanel: View {
    let state: AppState

    var body: some View {
        MenuPanel(state: state) { state.openWindow() }.modifier(WindowOpener(state: state))
    }
}

/// Only a view can open a window. This keeps the way to do it for whoever is not one.
private struct WindowOpener: ViewModifier {
    let state: AppState
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            state.openWindow = {
                openWindow(id: "main")
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
            }
        }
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
        if state.menuBar.isOn, Self.wasOpenedAtLogin {
            // Only the icon. SwiftUI has already made the window.
            NSApp.setActivationPolicy(.accessory)
            for window in NSApp.windows where window.canBecomeMain { window.close() }
        } else {
            // Also when started straight from the build folder, without a bundle.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        state.start()
        Presence.shared.start()
        // Before the end of this method, or a click that opened the app would be lost.
        if Notifier.isAvailable { UNUserNotificationCenter.current().delegate = self }
        // Without the icon, only the Dock is left to come back from. With no window either,
        // the app has nothing to show and quits, unless it is still removing something.
        state.menuBar.onChange = { [state] isOn in
            guard !isOn else { return }
            NSApp.setActivationPolicy(.regular)
            // The windows of a hidden app do not count as visible, and are still there.
            if !NSApp.isHidden, !Self.hasWindow(), !state.isActing { NSApp.terminate(nil) }
        }
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(windowDidBecomeMain), name: NSWindow.didBecomeMainNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
    }

    /// What macOS says to an app it opens as a login item.
    private static var wasOpenedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else {
            return false
        }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Opened again from the Finder or the Dock, with only the icon left.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !Self.hasWindow() else { return true }
        state.openWindow()
        return false
    }

    /// With the icon in the menu bar, the app goes on there. Closing the window during a
    /// cleaning also leaves it running; the Dock and the Window menu bring the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !state.isBusy && !state.menuBar.isOn
    }

    @objc private func windowDidBecomeMain(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// Out of the Dock when only the icon is left. The panel under it can never be main.
    @objc private func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing.canBecomeMain, state.menuBar.isOn else { return }
        if !Self.hasWindow(besides: closing) { NSApp.setActivationPolicy(.accessory) }
    }

    private static func hasWindow(besides closing: NSWindow? = nil) -> Bool {
        // A minimized window cannot become the main one.
        NSApp.windows.contains { $0 !== closing && ($0.isMiniaturized || $0.canBecomeMain && $0.isVisible) }
    }

    /// Quitting during a removal would leave a folder half removed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if state.isUninstalling {
            alert.messageText = "Um app ainda está sendo desinstalado."
            alert.informativeText = "Se sair agora, o que falta fica onde está, e um agente do app pode ficar parado até você entrar de novo no Mac."
        } else if state.archive.isCopying {
            alert.messageText = "Uma cópia para o HD ainda está em andamento."
            alert.informativeText = "Se sair agora, a cópia fica pela metade no HD. O original não é tocado."
        } else if state.archive.isRemoving {
            alert.messageText = "O HD ainda está sendo conferido."
            alert.informativeText = "Se sair agora, o original pode ficar no Mac. A cópia no HD não muda."
        } else if state.isMovingFiles {
            alert.messageText = "Ainda há arquivos sendo movidos."
            alert.informativeText = "Se sair agora, os que faltam ficam onde estão."
        } else if state.isChangingItem {
            alert.messageText = "Um item de início ainda está mudando."
            alert.informativeText = "Se sair agora, a mudança pode ficar pela metade."
        } else {
            alert.messageText = "A limpeza ainda está rodando."
            alert.informativeText = "Sair agora pode deixar uma pasta removida pela metade."
        }
        alert.addButton(withTitle: "Continuar")
        alert.addButton(withTitle: "Sair assim mesmo")
        // Asked from the panel, with no window: it would open behind the other apps.
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        let isSeen = await MainActor.run { NSApp.isActive && Self.hasWindow() }
        return Notifier.presentation(of: id, isSeen: isSeen)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let id = response.notification.request.identifier
        await MainActor.run {
            state.open(notice: id)
            state.openWindow()
        }
    }
}
