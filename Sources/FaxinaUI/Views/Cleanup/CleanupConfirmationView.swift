import FaxinaCore
import SwiftUI

/// The question before anything is removed. It shows `review` and nothing else:
/// what is listed here is what `CleanupModel.confirm` applies.
///
/// "Limpar agora" has no keyboard shortcut on purpose, and Return is swallowed.
struct CleanupConfirmationView: View {
    let model: CleanupModel
    let review: Review
    @FocusState private var cancelFocused: Bool

    private var permanent: [ApplyItem] { review.items.filter { $0.action == .delete } }
    /// Everything else, so that no item is ever left out of the lists.
    private var trashed: [ApplyItem] { review.items.filter { $0.action != .delete } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !review.items.isEmpty { panels }
            if !review.refused.isEmpty {
                CleanupRefusedList(refused: review.refused)
                    .frame(maxHeight: review.items.isEmpty ? .infinity : 110)
            } else if review.items.isEmpty {
                Spacer()
            }
            if !permanent.isEmpty { warning }
            buttons
        }
        .padding(28)
        .frame(width: 780, height: 590)
        .foregroundStyle(Theme.text)
        .background(Color(red: 0.18, green: 0.13, blue: 0.33))
        .preferredColorScheme(.dark)
        .defaultFocus($cancelFocused, true)
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    private var header: some View {
        let total = review.items.reduce(Int64(0)) { $0 + $1.candidate.realSize }
        let title = review.items.isEmpty ? "Nada para limpar" : "Limpar \(CleanupText.upTo(total))?"
        let subtitle =
            review.items.isEmpty
            ? "Nenhuma das pastas escolhidas pode ser removida agora."
            : "Na lista: \(CleanupText.folders(review.items.count)). Confira antes de continuar."
        return ScreenHeader(title: title, subtitle: subtitle)
    }

    private var panels: some View {
        HStack(alignment: .top, spacing: 12) {
            CleanupConfirmationPanel(
                title: "Apagar de vez", icon: "flame", tint: Theme.amber,
                detail: "Não passa pela Lixeira e não tem volta.", items: permanent)
            CleanupConfirmationPanel(
                title: "Vai para a Lixeira", icon: "trash", tint: Theme.lavender,
                detail: "Só libera espaço quando você esvaziar a Lixeira.", items: trashed)
        }
        .frame(maxHeight: .infinity)
    }

    private var warning: some View {
        Label {
            Text("Apagar de vez não tem volta. Para ter essas pastas de novo, é preciso recriá-las.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber)
        }
        .font(.system(size: 12, weight: .semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancelar") { model.cancel() }
                .buttonStyle(CapsuleButtonStyle())
                .keyboardShortcut(.cancelAction)
                .focused($cancelFocused)
            Button("Limpar agora") {
                Task { await model.confirm() }
            }
            .buttonStyle(CapsuleButtonStyle(prominent: true))
            .disabled(review.items.isEmpty)
        }
    }
}

private struct CleanupConfirmationPanel: View {
    let title: String
    let icon: String
    let tint: Color
    let detail: String
    let items: [ApplyItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading
            Text(verbatim: "\(CleanupText.folders(items.count)). \(detail)")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 14)
    }

    private var heading: some View {
        let total = items.reduce(Int64(0)) { $0 + $1.candidate.realSize }
        return HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(title).font(.system(size: 14, weight: .bold))
            Spacer(minLength: 4)
            Text(CleanupText.upTo(total)).font(.system(size: 13, weight: .semibold))
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.candidate.path) { item in
                    row(item)
                    Divider().overlay(Theme.cardStroke)
                }
            }
        }
    }

    /// The whole path, wrapped and never cut.
    private func row(_ item: ApplyItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(DisplayText.path(item.candidate.path))
                .font(.system(size: 11, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(CleanupText.upTo(item.candidate.realSize))
                .font(.system(size: 11))
                .fixedSize()
        }
        .padding(.vertical, 6)
    }
}

/// The chosen folders that failed the second check.
private struct CleanupRefusedList: View {
    let refused: [Refusal]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ficam como estão (\(refused.count))").font(.system(size: 13, weight: .bold))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(refused, id: \.path) { refusal in
                        row(refusal)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }

    private func row(_ refusal: Refusal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DisplayText.path(refusal.path)).font(.system(size: 11, design: .monospaced))
            Text(DisplayText.printable(refusal.reason))
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
