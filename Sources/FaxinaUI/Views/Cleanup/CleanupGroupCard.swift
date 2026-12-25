import AppKit
import FaxinaCore
import SwiftUI

/// One kind of folder, with a checkbox for all of them.
struct CleanupGroupCard: View {
    let model: CleanupModel
    let group: CleanupGroup
    let candidates: [Candidate]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 8)
            ForEach(candidates, id: \.path) { candidate in
                Divider().overlay(Theme.cardStroke)
                CleanupCandidateRow(candidate: candidate, selected: selection(candidate))
            }
        }
        .card(padding: 16)
    }

    private var header: some View {
        let total = candidates.reduce(Int64(0)) { $0 + $1.realSize }
        return HStack {
            Toggle(sources: candidates.map(selection), isOn: \.self) {
                Text(group.title).font(.system(size: 15, weight: .semibold))
            }
            .toggleStyle(.checkbox)
            Spacer()
            Text(CleanupText.upTo(total))
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private func selection(_ candidate: Candidate) -> Binding<Bool> {
        let model = model
        return Binding(
            get: { model.isSelected(candidate) },
            set: { model.set([candidate], selected: $0) })
    }
}

private struct CleanupCandidateRow: View {
    let candidate: Candidate
    @Binding var selected: Bool

    private var project: String {
        DisplayText.printable((candidate.projectPath as NSString).lastPathComponent)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Escolher \(DisplayText.path(candidate.path))", isOn: $selected)
                .toggleStyle(.checkbox)
                .labelsHidden()
            details.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 6) {
                Text(CleanupText.upTo(candidate.realSize))
                    .font(.system(size: 13, weight: .semibold))
                CleanupActionBadge(action: CleanupModel.action(for: candidate))
            }
            .fixedSize()
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Mostrar no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: candidate.path)])
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(project).font(.system(size: 13, weight: .semibold))
            Text(DisplayText.path(candidate.path))
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(DisplayText.path(candidate.path))
            if let howToRecreate = candidate.howToRecreate {
                Text(verbatim: "Para recriar: " + DisplayText.printable(howToRecreate))
            }
            Text(DisplayText.printable(candidate.reason))
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.secondaryText)
    }
}

/// Whether a folder is deleted for good or goes to the Trash.
private struct CleanupActionBadge: View {
    let action: ActionKind

    var body: some View {
        let permanent = action == .delete
        Text(permanent ? "apagar" : "Lixeira")
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(Theme.ink)
            .background(permanent ? Theme.amber : Theme.lavender, in: Capsule())
    }
}
