import AppKit
import SwiftUI

extension View {
    /// Runs while the window can be seen: not while it is closed, minimized or covered.
    func whileVisible(_ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(WhileVisible(action: action))
    }
}

private struct WhileVisible: ViewModifier {
    let action: @MainActor () async -> Void
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .background(WindowVisibility(visible: $visible))
            .task(id: visible) { if visible { await action() } }
    }
}

private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = { visible = $0 }
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification,
                    object: window)
            }
            // Not during the update of the view that is adding this one.
            Task { [weak self] in self?.changed() }
        }

        @objc private func changed() {
            onChange?(window?.occlusionState.contains(.visible) == true)
        }
    }
}
