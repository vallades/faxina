import AppKit
import FaxinaCore
import SwiftUI

struct HistoryView: View {
    let model: HistoryModel
    /// So that closing the warning does not leave "nothing here" for a history that was not read.
    @State private var unreadable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Histórico", subtitle: "O que a Faxina fez neste Mac, do mais recente ao mais antigo.")
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(32)
        .onAppear(perform: reload)
    }

    @ViewBuilder private var content: some View {
        if !model.entries.isEmpty {
            list
        } else if unreadable {
            Button("Tentar de novo", action: reload)
                .buttonStyle(CapsuleButtonStyle())
        } else {
            EmptyState(
                art: .history, title: "Nada por aqui ainda",
                detail: "O que a Faxina remover aparece nesta tela."
            ) {}
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(model.entries, id: \.operationID) { entry in
                    HistoryRow(entry: entry)
                }
            }
        }
    }

    private func reload() {
        model.load()
        unreadable = model.errorMessage != nil
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            description
            Spacer(minLength: 0)
            trailing
        }
        .card(padding: 14)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DisplayText.path(entry.path))
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(DisplayText.path(entry.path))
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(DisplayText.dateTime(entry.date)).foregroundStyle(Theme.secondaryText)
                Text(outcome).fontWeight(.semibold).foregroundStyle(outcomeColor)
            }
            .font(.system(size: 12))
            if let detail = entry.detail {
                Text(DisplayText.printable(detail))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
            }
        }
    }

    private var trailing: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text(DisplayText.size(entry.size))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
            if let item = trashedItem {
                // Only opens the Finder: nothing is changed.
                Button("Mostrar na Lixeira") {
                    NSWorkspace.shared.activateFileViewerSelecting([item])
                }
                .buttonStyle(CapsuleButtonStyle())
            }
        }
    }

    /// Where the item is in the Trash, while it is still there.
    private var trashedItem: URL? {
        guard let path = entry.trashPath,
            // Does not follow symbolic links.
            (try? FileManager.default.attributesOfItem(atPath: path)) != nil
        else { return nil }
        return URL(fileURLWithPath: path)
    }

    private var outcome: String {
        switch entry.outcome {
        case .started: "em andamento ou interrompido"
        case .deleted: entry.ranCommand ? "limpo pelo próprio programa" : "apagado"
        case .trashed: "na Lixeira"
        case .done: entry.action == .archive ? "copiado para o HD" : (entry.action == .turnOn ? "ligado" : "desligado")
        case .failed: "falhou"
        case .partial: entry.action == .trash ? "na Lixeira, confira" : (entry.ranCommand ? "limpo em parte" : "apagado em parte")
        }
    }

    private var outcomeColor: Color {
        switch entry.outcome {
        case .started, .failed, .partial: Theme.amber
        case .deleted, .trashed, .done: Theme.lavender
        }
    }
}
