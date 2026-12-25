import AppKit
import FaxinaCore
import SwiftUI

/// What really happened to each folder.
struct CleanupDoneView: View {
    let state: AppState
    let review: Review
    let results: [ApplyResult]
    /// The engine stopped with an error, so `results` does not cover every folder.
    let stoppedEarly: Bool

    private var kept: [(path: String, reason: String)] { CleanupModel.kept(review, results) }

    private var succeeded: Bool {
        !stoppedEarly && kept.isEmpty && !results.isEmpty
            && results.allSatisfy { CleanupOutcome($0.outcome).succeeded }
    }

    private var title: String {
        if succeeded { return "Limpeza concluída" }
        let touched = results.contains {
            switch $0.outcome {
            case .deleted, .trashed, .partial: true
            case .refused, .failed: false
            }
        }
        return touched || stoppedEarly ? "Terminou com pendências" : "Nada foi removido"
    }

    private var deleted: [ApplyResult] {
        results.filter { $0.outcome == .deleted }
    }

    private var trashed: [ApplyResult] {
        results.filter { if case .trashed = $0.outcome { true } else { false } }
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            totals
            partialNote
            list
            if !trashed.isEmpty { trashNote }
            buttons
        }
        .padding(24)
    }

    private var header: some View {
        VStack(spacing: 8) {
            if succeeded { Art(name: .clean, side: 110) }
            Text(title).font(.system(size: 26, weight: .bold))
        }
    }

    private var totals: some View {
        HStack(spacing: 12) {
            total("Apagado de vez", deleted)
            total("Movido para a Lixeira", trashed)
        }
    }

    private func total(_ title: String, _ done: [ApplyResult]) -> some View {
        let size = done.reduce(Int64(0)) { $0 + $1.item.candidate.realSize }
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(done.isEmpty ? "nada" : CleanupText.upTo(size)).font(.system(size: 22, weight: .bold))
            Text(CleanupText.folders(done.count))
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    @ViewBuilder private var partialNote: some View {
        let count = results.count { if case .partial = $0.outcome { true } else { false } }
        if count > 0 {
            Label(
                "Removidas só em parte, fora dos totais: \(CleanupText.folders(count)). Confira na lista.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.amber)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(results, id: \.item.candidate.path) { result in
                    CleanupResultRow(result: result)
                    Divider().overlay(Theme.cardStroke)
                }
                ForEach(kept, id: \.path) { folder in
                    CleanupKeptRow(path: folder.path, reason: folder.reason)
                    Divider().overlay(Theme.cardStroke)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .card(padding: 14)
    }

    private var trashNote: some View {
        HStack(spacing: 12) {
            Text("O que foi para a Lixeira continua ocupando espaço até você esvaziá-la.")
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Abrir a Lixeira") {
                // Only opens it. Emptying is up to the person, in the Finder.
                NSWorkspace.shared.open(URL.homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory))
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .card(padding: 12)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Ver histórico") { state.section = .history }
                .buttonStyle(CapsuleButtonStyle())
            CleanupRescanButton(model: state.cleanup)
        }
    }
}

/// How an outcome is told. Only deleted and trashed count as cleaned.
private struct CleanupOutcome {
    let label: String
    let icon: String
    let tint: Color
    var detail: String?
    var succeeded = false

    init(_ outcome: ApplyResult.Outcome) {
        switch outcome {
        case .deleted:
            label = "Apagada de vez"
            icon = "checkmark.circle.fill"
            tint = Theme.lavender
            succeeded = true
        case .trashed:
            label = "Na Lixeira"
            icon = "trash.circle.fill"
            tint = Theme.lavender
            succeeded = true
        case .refused(let reason):
            label = "Mantida, nada foi tocado"
            icon = "minus.circle.fill"
            tint = Theme.amber
            detail = reason
        case .failed(let reason):
            label = "Não foi removida"
            icon = "xmark.circle.fill"
            tint = Theme.amber
            detail = reason
        case .partial(let reason):
            label = "Removida só em parte"
            icon = "exclamationmark.triangle.fill"
            tint = Theme.amber
            detail = reason
        }
    }
}

private struct CleanupResultRow: View {
    let result: ApplyResult

    var body: some View {
        let outcome = CleanupOutcome(result.outcome)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: outcome.icon).foregroundStyle(outcome.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(DisplayText.path(result.item.candidate.path))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                Text(outcome.label).font(.system(size: 12, weight: .semibold))
                if let detail = outcome.detail {
                    Text(DisplayText.printable(detail))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if outcome.succeeded {
                Text(CleanupText.upTo(result.item.candidate.realSize))
                    .font(.system(size: 12))
                    .fixedSize()
            }
        }
        .padding(.vertical, 8)
    }
}

/// A chosen folder that was left as it was.
private struct CleanupKeptRow: View {
    let path: String
    let reason: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "minus.circle.fill").foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text(DisplayText.path(path))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                Text("Mantida").font(.system(size: 12, weight: .semibold))
                Text(DisplayText.printable(reason))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }
}
