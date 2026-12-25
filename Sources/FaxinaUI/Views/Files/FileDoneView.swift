import AppKit
import FaxinaCore
import SwiftUI

/// What really happened to each file.
struct FileDoneView: View {
    let state: AppState
    let model: FileMoveModel
    let review: FileReview
    let results: [FileResult]
    let stoppedEarly: Bool

    private var moved: [FoundFile] {
        results.filter { if case .trashed = $0.outcome { true } else { false } }.map(\.file)
    }

    /// Something is in the Trash, even if it is not what was expected.
    private var touched: Bool {
        results.contains {
            switch $0.outcome {
            case .trashed, .partial, .deleted: true
            case .refused, .failed: false
            }
        }
    }

    private var pending: [(path: String, reason: String)] {
        results.compactMap { result in
            switch result.outcome {
            case .trashed, .deleted: nil
            case .refused(let reason): (result.file.path, reason)
            case .failed(let reason): (result.file.path, "Não foi movido: " + reason)
            case .partial(let reason): (result.file.path, "Confira: " + reason)
            }
        } + FileMoveModel.kept(review, results)
    }

    var body: some View {
        let pending = pending
        VStack(spacing: 14) {
            if pending.isEmpty && !stoppedEarly { Art(name: .clean, side: 110) }
            Text(
                pending.isEmpty && !stoppedEarly
                    ? "Pronto" : (touched ? "Terminou com pendências" : "Nada foi movido")
            )
            .font(.system(size: 26, weight: .bold))
            if !moved.isEmpty {
                Text(
                    "Na Lixeira: \(FileText.files(moved.count)), \(FileText.total(moved)). "
                        + "O espaço só é liberado quando você a esvaziar."
                )
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(moved) { row($0.path, "Na Lixeira", "trash.circle.fill", Theme.lavender) }
                    ForEach(pending, id: \.path) {
                        row($0.path, DisplayText.printable($0.reason), "minus.circle.fill", Theme.amber)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .card(padding: 14)
            HStack(spacing: 10) {
                Button("Abrir a Lixeira") {
                    // Only opens it. Emptying is up to the person, in the Finder.
                    NSWorkspace.shared.open(
                        URL.homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory))
                }
                Button("Ver histórico") { state.section = .history }
                Button("Voltar à lista") { model.backToResults() }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .padding(24)
    }

    private func row(_ path: String, _ note: String, _ icon: String, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(DisplayText.path(path))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                Text(note).font(.system(size: 12, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}
