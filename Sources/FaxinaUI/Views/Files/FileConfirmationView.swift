import FaxinaCore
import SwiftUI

/// The question before any file moves. It shows `review` and nothing else: what
/// is listed here is what `FileMoveModel.confirm` moves.
///
/// "Mover" has no keyboard shortcut on purpose, and Return is swallowed.
struct FileConfirmationView: View {
    let model: FileMoveModel
    let review: FileReview
    let tone: Tone
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: review.items.isEmpty
                    ? "Nada para mover" : "Mover \(FileText.files(review.items.count)) para a Lixeira?",
                subtitle: review.items.isEmpty
                    ? "Nenhum dos arquivos escolhidos pode ser movido agora."
                    : "Ao todo, \(FileText.total(review.items)). O espaço só é liberado quando você esvaziar a Lixeira.")
            if review.items.isEmpty {
                Spacer(minLength: 0)
            } else {
                rows(review.items.map { ($0.path, "até " + DisplayText.size($0.size), review.keepers[$0.path]?.path) })
                    .frame(maxHeight: .infinity)
            }
            if !review.refused.isEmpty {
                Text("Ficam como estão (\(review.refused.count))").font(.system(size: 13, weight: .bold))
                rows(review.refused.map { ($0.path, $0.reason, nil) }).frame(maxHeight: 150)
            }
            let last = review.items.filter { model.lastCopies.contains($0.path) }
            if !last.isEmpty {
                Label(
                    last.count == 1
                        ? "\(DisplayText.path(last[0].path)) é a cópia que ficou de um duplicado: as outras já foram para a Lixeira."
                        : "\(last.count) destes arquivos são a cópia que ficou de um duplicado: as outras já foram para a Lixeira.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !review.items.isEmpty {
                Text(
                    "Se a pasta é sincronizada (iCloud Drive, por exemplo), o arquivo também sai dos seus outros aparelhos."
                        + (review.keepers.isEmpty
                            ? "" : " Só o conteúdo é comparado: etiquetas e comentários do Finder vão com a cópia movida.")
                )
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button("Mover para a Lixeira") {
                    Task { await model.confirm() }
                }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .disabled(review.items.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 720, height: 540)
        .foregroundStyle(Theme.text)
        .background(tone.sheet)
        .preferredColorScheme(.dark)
        .defaultFocus($cancelFocused, true)
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    /// The whole path, wrapped and never cut. `keeper` is the copy that stays.
    private func rows(_ items: [(path: String, note: String, keeper: String?)]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.path) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DisplayText.path(item.path))
                            if let keeper = item.keeper {
                                Text("Fica: " + DisplayText.path(keeper)).foregroundStyle(Theme.secondaryText)
                            }
                        }
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(DisplayText.printable(item.note))
                            .font(.system(size: 11))
                            .frame(maxWidth: 240, alignment: .trailing)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    Divider().overlay(Theme.cardStroke)
                }
            }
        }
        .card(padding: 12)
    }
}
