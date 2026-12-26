import AppKit
import FaxinaCore
import SwiftUI

/// Before anything is written on the disk.
struct ArchiveCopyQuestion: View {
    let model: ArchiveModel
    let review: ArchiveReview
    @FocusState private var cancelFocused: Bool

    private var isResuming: Bool { review.request.resuming != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: isResuming ? "Continuar a cópia para o HD?" : "Copiar \(ArchiveText.content(review)) para o HD?",
                subtitle: "O original não é tocado. A remoção dele é outra pergunta, depois da cópia conferida.")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        row("De", DisplayText.path(review.request.source))
                        row("Para", ArchiveText.place(review))
                        if isResuming {
                            row("Feito", "\(DisplayText.size(review.alreadyThere)) de \(DisplayText.size(review.size))")
                        }
                        row("Disco", "\(DisplayText.printable(review.volume.name)), \(review.volume.formatName), \(DisplayText.size(review.volume.free)) livres")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 16)
                    ForEach(Array(ArchiveText.warnings(review).enumerated()), id: \.offset) { _, warning in
                        ArchiveWarning(text: warning.text, items: warning.items, count: warning.count)
                    }
                }
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button(isResuming ? "Continuar a cópia" : "Copiar para o HD") { Task { await model.confirm() } }.buttonStyle(CapsuleButtonStyle(prominent: true))
            }
        }
        .archiveSheet(focus: $cancelFocused, height: 480)
    }

    private func row(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 12, weight: .semibold)).frame(width: 50, alignment: .leading)
            Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ArchiveWarning: View {
    let text: String
    let items: [String]
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(text) (\(count))", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(items.prefix(20).enumerated()), id: \.offset) { _, item in
                Text(DisplayText.printable(item)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondaryText)
            }
            if count > min(items.count, 20), !items.isEmpty {
                Text("e mais \(count - min(items.count, 20))").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

/// Before the original goes to the Trash. The button that does it has no keyboard
/// shortcut on purpose, and Return is swallowed.
struct ArchiveRemovalQuestion: View {
    let model: ArchiveModel
    let copy: ArchiveCopy
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Mover o original para a Lixeira?",
                subtitle: "Antes, a Faxina lê a cópia inteira de novo no HD e compara com o original. Uma diferença basta para ele ficar.")
            VStack(alignment: .leading, spacing: 8) {
                Text("Sai do lugar").font(.system(size: 12, weight: .semibold))
                Text(DisplayText.path(copy.review.request.source)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                Text(ArchiveText.content(copy.review)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 16)
            VStack(alignment: .leading, spacing: 10) {
                note(
                    "O HD não vira backup",
                    "Depois de esvaziar a Lixeira, a cópia do HD será a única. Se o HD falhar, não há outra.")
                note(
                    "Teste antes",
                    "Projetos podem usar arquivos de outras pastas, e a Faxina não tem como saber. Abra a cópia pelo HD e veja se está tudo lá.")
            }
            .card(padding: 16)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Abrir no HD") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: copy.review.destination)])
                }
                .buttonStyle(CapsuleButtonStyle())
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button("Mover para a Lixeira") { Task { await model.confirmRemoval() } }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
            }
        }
        .archiveSheet(focus: $cancelFocused, height: 480)
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.amber)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    fileprivate func archiveSheet(focus: FocusState<Bool>.Binding, height: CGFloat) -> some View {
        padding(28)
            .frame(width: 680, height: height)
            .foregroundStyle(Theme.text)
            .background(Tone.blue.sheet)
            .preferredColorScheme(.dark)
            .defaultFocus(focus, true)
            .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }
}
