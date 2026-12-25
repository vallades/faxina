import AppKit
import FaxinaCore
import SwiftUI

/// How much each Trash holds. Emptying is left to the Finder.
struct TrashView: View {
    let state: AppState

    private var model: TrashModel { state.trash }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            Group {
                switch model.phase {
                case .idle: start
                case .scanning:
                    CleanupProgressView(title: "Medindo as Lixeiras…", progress: "") { model.reset() }
                case .results(let found, let date): results(found, date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Lixeiras",
                subtitle: "Mostra quanto espaço a sua Lixeira e as dos discos externos ocupam. "
                    + "A Faxina não esvazia nenhuma: isso você faz no Finder.")
            Spacer(minLength: 0)
            Image(systemName: "trash")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Theme.lavender)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") {
                Task { await model.scan() }
            }
        }
        .padding(24)
    }

    private func results(_ found: [TrashSummary], _ date: Date) -> some View {
        let total = found.reduce(0) { $0 + $1.size }
        let denied = found.contains { $0.content == .denied }
        let complete = found.allSatisfy { if case .read(_, _, false) = $0.content { true } else { false } }
        return VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Lixeiras",
                subtitle: (complete ? "Ao todo" : "No que deu para ler") + ", até \(DisplayText.size(total)). "
                    + "Medido às \(date.formatted(date: .omitted, time: .shortened))."
                    + (model.isOutdated ? " Algo foi removido depois disso: verifique de novo." : ""))
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(found) { row($0) }
                    if denied {
                        FullDiskAccessNote(text: Self.accessText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card(padding: 16)
                    }
                }
            }
            HStack(spacing: 12) {
                Text("Esvaziar a Lixeira no Finder apaga tudo de vez, sem volta.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
                Button("Verificar de novo") {
                    Task { await model.scan() }
                }
                .buttonStyle(CapsuleButtonStyle())
                Button("Abrir no Finder") {
                    // The Finder shows the items of every disk together.
                    if let path = found.first?.path { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
            }
            .card(padding: 14)
        }
        .padding(24)
    }

    private static let accessText =
        "O macOS só deixa medir a Lixeira com o Acesso Total ao Disco. "
        + "Sem ele, dá para abri-la no Finder do mesmo jeito."

    private func row(_ trash: TrashSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: trash.volume == nil ? "trash" : "externaldrive")
                .font(.system(size: 18))
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(trash.volume.map { "Disco " + DisplayText.printable($0) } ?? "Sua Lixeira")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(detail(trash))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .read(let size, let items, _) = trash.content, items > 0 {
                Text("até \(DisplayText.size(size))").font(.system(size: 16, weight: .bold)).monospacedDigit()
            }
        }
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ trash: TrashSummary) -> String {
        switch trash.content {
        case .read(_, 0, _): "Vazia"
        case .read(_, let items, let incomplete):
            (items == 1 ? "1 item" : "\(items) itens")
                + (incomplete ? ". Parte não pôde ser lida, então pode haver mais." : "")
        case .protected: "Está protegida, ou guarda algo protegido, então não foi lida."
        case .denied: "O macOS não deixou ler."
        case .unreadable: "Não foi possível ler."
        }
    }
}
