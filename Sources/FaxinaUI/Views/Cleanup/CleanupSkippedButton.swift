import FaxinaCore
import SwiftUI

/// "Ignorados (n)": the folders the scan left out, and why.
struct CleanupSkippedButton: View {
    let skipped: [Skipped]
    @State private var showing = false

    var body: some View {
        Button("Ignorados (\(skipped.count))") { showing = true }
            .buttonStyle(CapsuleButtonStyle())
            .disabled(skipped.isEmpty)
            .sheet(isPresented: $showing) {
                CleanupSkippedSheet(skipped: skipped) { showing = false }
            }
    }
}

private struct CleanupSkippedSheet: View {
    let skipped: [Skipped]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Ignorados", subtitle: "Estas pastas ficam como estão.")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(skipped.enumerated()), id: \.offset) { _, item in
                        row(item)
                        Divider().overlay(Theme.cardStroke)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Fechar", action: close)
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 640, height: 500)
        .foregroundStyle(Theme.text)
        .background(Backdrop())
        .preferredColorScheme(.dark)
    }

    private func row(_ item: Skipped) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(DisplayText.path(item.path))
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
            Text(DisplayText.printable(item.reason))
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
