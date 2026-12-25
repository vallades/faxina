import AppKit
import FaxinaCore
import SwiftUI

/// The question before any cache is removed. It shows `review` and nothing else: what is
/// listed here is what `JunkModel.confirm` removes.
///
/// "Limpar agora" has no keyboard shortcut on purpose, and Return is swallowed.
struct JunkConfirmationView: View {
    let model: JunkModel
    let review: CacheReview
    @FocusState private var cancelFocused: Bool

    private var permanent: [CacheItem] { review.items.filter { $0.action == .delete } }
    /// Everything else, so that no item is ever left out of the lists.
    private var trashed: [CacheItem] { review.items.filter { $0.action != .delete } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: review.items.isEmpty ? "Nada para limpar" : "Limpar \(total(review.items))?",
                subtitle: review.items.isEmpty
                    ? "Nenhum dos caches escolhidos pode ser removido agora."
                    : "Na lista: \(JunkText.caches(review.items.count)). Confira antes de continuar.")
            if !permanent.isEmpty {
                panel(
                    "Apagar de vez", "flame", Theme.amber,
                    "Não passa pela Lixeira. O navegador cria de novo, e alguns sites podem abrir mais devagar na primeira vez.",
                    permanent)
            }
            if !trashed.isEmpty {
                panel(
                    "Vai para a Lixeira", "trash", Theme.lavender,
                    "Se um app estranhar, dá para devolver. Só libera espaço quando você esvaziar a Lixeira.", trashed)
            }
            if !review.refused.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ficam como estão (\(review.refused.count))").font(.system(size: 13, weight: .bold))
                    rows(review.refused.map { ($0.path, $0.reason) })
                }
                .card(padding: 12)
                .frame(maxHeight: review.items.isEmpty ? .infinity : 130)
            } else if review.items.isEmpty {
                Spacer()
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button("Limpar agora") { Task { await model.confirm() } }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
                    .disabled(review.items.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 720, height: 580)
        .foregroundStyle(Theme.text)
        .background(Tone.green.sheet)
        .preferredColorScheme(.dark)
        .defaultFocus($cancelFocused, true)
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    private func total(_ items: [CacheItem]) -> String { CleanupText.upTo(items.reduce(Int64(0)) { $0 + $1.size }) }

    private func panel(
        _ title: String, _ icon: String, _ tint: Color, _ detail: String, _ items: [CacheItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).font(.system(size: 14, weight: .bold))
                Spacer(minLength: 4)
                Text(total(items)).font(.system(size: 13, weight: .semibold))
            }
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            rows(items.map { ($0.path, CleanupText.upTo($0.size)) })
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card(padding: 14)
    }

    /// The whole path, wrapped and never cut.
    private func rows(_ items: [(path: String, note: String)]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.path) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(DisplayText.path(item.path))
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
    }
}

/// What really happened to each cache.
struct JunkDoneView: View {
    let state: AppState
    let review: CacheReview
    let results: [CacheResult]
    let stoppedEarly: Bool

    var body: some View {
        let deleted = results.filter { $0.outcome == .deleted }.map(\.item)
        let trashed = results.filter { if case .trashed = $0.outcome { true } else { false } }.map(\.item)
        let pending = pending
        let partial = results.contains { if case .partial = $0.outcome { true } else { false } }
        let clean = pending.isEmpty && !stoppedEarly
        VStack(spacing: 14) {
            if clean { Art(name: .clean, side: 110) }
            Text(
                clean
                    ? "Limpeza concluída"
                    : (deleted.isEmpty && trashed.isEmpty && !partial ? "Nada foi removido" : "Terminou com pendências")
            )
            .font(.system(size: 26, weight: .bold))
            HStack(spacing: 12) {
                total("Apagado de vez", deleted)
                total("Movido para a Lixeira", trashed)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(deleted) { row($0.path, "Apagado de vez", "checkmark.circle.fill", Theme.lavender) }
                    ForEach(trashed) { row($0.path, "Na Lixeira", "trash.circle.fill", Theme.lavender) }
                    ForEach(pending, id: \.path) {
                        row($0.path, DisplayText.printable($0.reason), "minus.circle.fill", Theme.amber)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .card(padding: 14)
            if !trashed.isEmpty {
                Text("O que foi para a Lixeira continua ocupando espaço até você esvaziá-la.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 10) {
                if !trashed.isEmpty {
                    Button("Abrir a Lixeira") {
                        // Only opens it. Emptying is up to the person, in the Finder.
                        NSWorkspace.shared.open(
                            URL.homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory))
                    }
                }
                Button("Ver histórico") { state.section = .history }
                Button("Verificar de novo") { Task { await state.junk.scan() } }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .padding(24)
    }

    private var pending: [(path: String, reason: String)] {
        results.compactMap { result in
            switch result.outcome {
            case .deleted, .trashed: nil
            case .refused(let reason): (result.item.path, reason)
            case .failed(let reason): (result.item.path, "Não foi removido: " + reason)
            case .partial(let reason): (result.item.path, "Removido só em parte: " + reason)
            }
        } + JunkModel.kept(review, results)
    }

    private func total(_ title: String, _ items: [CacheItem]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(items.isEmpty ? "nada" : CleanupText.upTo(items.reduce(Int64(0)) { $0 + $1.size }))
                .font(.system(size: 22, weight: .bold))
            Text(JunkText.caches(items.count)).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private func row(_ path: String, _ note: String, _ icon: String, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(DisplayText.path(path)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                Text(note).font(.system(size: 12, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}
