import FaxinaCore
import SwiftUI

/// What was archived, on any disk, connected or not.
struct ArchiveListView: View {
    let model: ArchiveModel
    @State private var forgetting: ArchiveRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ScreenHeader(
                    title: "Já arquivados",
                    subtitle: "HDs falham com o tempo. Confira de vez em quando se o que está lá continua igual.")
                Spacer(minLength: 0)
                Button("Arquivar outro") { model.leaveList() }.buttonStyle(CapsuleButtonStyle())
            }
            if let notice = model.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.lavender)
            }
            if model.records.isEmpty {
                Spacer()
                Text("Nada arquivado ainda.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(model.records) { row($0) }
                    }
                }
            }
        }
        .padding(24)
        .confirmationDialog(
            "Tirar “\(DisplayText.printable(forgetting?.name ?? ""))” da lista?",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting
        ) { record in
            Button("Tirar da lista") { model.forget(record) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Nada muda no HD nem no Mac. A Faxina só deixa de lembrar desse item, e não poderá conferi-lo de novo.")
        }
    }

    private func row(_ record: ArchiveRecord) -> some View {
        let connected = model.isConnected(record)
        let (status, color) = Self.status(record)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: record.isFolder ? "folder.fill" : "doc.fill")
                    .foregroundStyle(Theme.lavender)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text(DisplayText.printable(record.name)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(DisplayText.printable(([record.diskName, record.folder].filter { !$0.isEmpty }).joined(separator: "/")))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(status).font(.system(size: 12)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(DisplayText.size(record.size)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text(record.diskUUID == nil ? "HD sem identificador" : connected ? "HD ligado" : "HD desligado").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                }
            }
            HStack(spacing: 8) {
                Button("Tirar da lista") { forgetting = record }.buttonStyle(CapsuleButtonStyle())
                Spacer()
                if record.finishedAt == nil {
                    Button("Continuar a cópia") { Task { await model.resume(record) } }
                        .buttonStyle(CapsuleButtonStyle(prominent: connected))
                } else {
                    if record.removedAt == nil, !record.isIncomplete, record.problem == nil {
                        Button("Remover o original…") { Task { await model.askRemoval(record) } }.buttonStyle(CapsuleButtonStyle())
                    }
                    Button("Conferir de novo") { Task { await model.verify(record) } }
                        .buttonStyle(CapsuleButtonStyle(prominent: connected))
                }
            }
        }
        .card(padding: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DisplayText.printable(record.name))
    }

    static func status(_ record: ArchiveRecord) -> (text: String, color: Color) {
        guard record.finishedAt != nil else {
            return ("A cópia não terminou, e a Faxina não mexeu no original.", Theme.amber)
        }
        if let problem = record.problem { return (DisplayText.printable(problem), Theme.amber) }
        var parts: [String] = []
        if let date = record.checkedAt { parts.append("Conferido em \(DisplayText.dateTime(date))") }
        if record.isIncomplete {
            parts.append("faltou o que o disco não guarda")
        } else if record.removedAt != nil {
            parts.append("o original foi para a Lixeira")
        } else {
            parts.append("o original não foi removido")
        }
        return (parts.joined(separator: "; ") + ".", record.isIncomplete ? Theme.amber : Theme.secondaryText)
    }
}
