import SwiftUI

/// Scanning, checking again and cleaning. Without `cancel` there is no way to stop.
struct CleanupProgressView: View {
    let title: String
    /// Already made printable by the model.
    let progress: String
    let cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Art(name: .broom, side: 140)
            Text(title).font(.system(size: 22, weight: .bold))
            ProgressView()
                .progressViewStyle(.linear)
                .tint(Theme.lavender)
                .frame(maxWidth: 360)
            Text(progress)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 520, minHeight: 16)
            if let cancel {
                Button("Cancelar", action: cancel)
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
            } else {
                Text("Aguarde terminar antes de fechar o app.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(32)
    }
}
