import FaxinaCore
import SwiftUI

/// A titled list of folders with its "Adicionar" button.
struct FolderCard: View {
    let title: String
    let detail: String
    let icon: String
    let paths: [String]
    let add: () -> Void
    let remove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if paths.isEmpty {
                Text("Nenhuma pasta ainda.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                rows
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button(action: add) {
                Label("Adicionar", systemImage: "plus")
            }
            .buttonStyle(CapsuleButtonStyle())
            .accessibilityLabel("Adicionar em \(title)")
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                if index > 0 {
                    Theme.cardStroke.frame(height: 1)
                }
                row(path)
            }
        }
    }

    private func row(_ path: String) -> some View {
        let shown = DisplayText.path(path)
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.lavender).frame(width: 16)
            Text(shown)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(shown)
            Spacer(minLength: 0)
            Button {
                remove(path)
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remover \(shown)")
        }
        .padding(.vertical, 5)
    }
}
