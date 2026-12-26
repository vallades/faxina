import AppKit
import FaxinaCore
import SwiftUI

/// "Desinstalar": one screen per phase of `UninstallModel`.
struct UninstallView: View {
    let state: AppState

    private var model: UninstallModel { state.uninstall }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: confirming) {
            if case .confirming(let review) = model.phase {
                UninstallConfirmationView(model: model, review: review)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            start
        case .scanning:
            CleanupProgressView(title: "Medindo os apps…", progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Conferindo o que você escolheu…", progress: "") { model.cancel() }
        case .results, .confirming:
            if let found = model.found {
                UninstallResultsView(model: model, found: found)
            } else {
                // The question is about what stayed from the time before.
                Color.clear
            }
        case .moving:
            VStack(spacing: 0) {
                CleanupProgressView(title: "Movendo para a Lixeira…", progress: model.progress, cancel: nil)
                Button(model.isStopping ? "Parando…" : "Parar") { model.stop() }
                    .buttonStyle(CapsuleButtonStyle())
                    .disabled(model.isStopping)
            }
        case .done(let review, let results, let stoppedEarly):
            UninstallDoneView(state: state, review: review, results: results, stoppedEarly: stoppedEarly)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Desinstalar",
                subtitle: "O app sai junto com as sobras que ele espalhou pelo Mac. Tudo vai para a Lixeira. "
                    + "Verificar só lê: nada sai sem a sua confirmação.")
            Spacer(minLength: 0)
            Image(systemName: "xmark.app")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Theme.coral)
                .accessibilityHidden(true)
            Text("Os apps da Apple ficam de fora. As sobras são procuradas na sua pasta Biblioteca.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") { Task { await model.scan() } }
        }
        .padding(24)
    }

    private var confirming: Binding<Bool> {
        let model = state.uninstall
        return Binding(
            get: { if case .confirming = model.phase { true } else { false } },
            set: { shown in
                if !shown, case .confirming = model.phase { model.cancel() }
            })
    }
}

enum UninstallText {
    static func apps(_ count: Int) -> String { count == 1 ? "1 app" : "\(count) apps" }
    static func leftovers(_ count: Int) -> String { count == 1 ? "1 sobra" : "\(count) sobras" }

    static func order(_ order: UninstallModel.Order) -> String {
        switch order {
        case .size: "Maiores primeiro"
        case .name: "Por nome"
        case .use: "Sem uso há mais tempo"
        }
    }

    static func kind(_ kind: Leftover.Kind) -> String {
        switch kind {
        case .data, .container: "Dados do app"
        case .group: "Dados compartilhados"
        case .preferences: "Preferências"
        case .cache: "Cache"
        case .web: "Dados de internet"
        case .logs: "Logs"
        case .state: "Janelas salvas"
        case .scripts: "Scripts"
        case .agent: "Abre com o Mac"
        }
    }

    /// Why it does not come chosen.
    static func doubt(_ leftover: Leftover) -> String? {
        guard !leftover.isCertain else { return nil }
        return leftover.kind == .group ? "outro app do mesmo fabricante pode usar" : "só o nome confere: veja se é dele"
    }

    /// What only the person who made it can tell apart from rubbish.
    static let mayHoldWork: Set<Leftover.Kind> = [.data, .container, .group]

    static func used(_ item: AppItem, now: Date = Date()) -> String {
        guard let date = item.app.lastUsed else { return item.app.version.map { "Versão \($0)" } ?? "Sem registro de uso" }
        return Calendar.current.isDate(date, inSameDayAs: now) ? "Usado hoje" : "Usado " + FileText.since(date, now: now)
    }

    static func block(_ item: AppItem) -> String? {
        if item.isGone { return "O app já saiu. Faltam as sobras." }
        return switch item.app.block {
        case .systemParts?: "Instala partes no sistema: use o desinstalador do fabricante"
        case .strangeID?: "O identificador dele não é confiável, então fica como está"
        case nil: item.app.needsFinder ? "Pede a senha de administrador: arraste para a Lixeira no Finder e volte aqui" : nil
        }
    }
}

private struct UninstallResultsView: View {
    @Bindable var model: UninstallModel
    let found: AppScanResult

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Desinstalar",
                subtitle: "O app sai junto com as sobras que ele espalhou pelo Mac. Tudo vai para a Lixeira.")
            controls
            if found.isProtected { ProtectedAppsNote() }
            if found.isLimited {
                HStack(spacing: 12) {
                    Text("Sem o Acesso Total ao Disco, os dados isolados dos apps ficam de fora.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 0)
                    FullDiskAccessButton()
                }
            }
            list
            footer
        }
        .padding(24)
        .whileVisible {
            while !Task.isCancelled {
                await model.refreshOpen()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                TextField("Buscar app", text: $model.search).textFieldStyle(.plain).font(.system(size: 13))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(width: 220)
            .background(Color.black.opacity(0.22), in: Capsule())
            Picker("Ordem", selection: $model.order) {
                ForEach(UninstallModel.Order.allCases) { Text(UninstallText.order($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var list: some View {
        let items = model.listed
        if items.isEmpty {
            Text(found.items.isEmpty ? "Nenhum app que a Faxina possa tirar." : "Nenhum app com esse nome.")
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider().overlay(Theme.cardStroke) }
                        UninstallRowView(model: model, item: item, isExpanded: isExpanded(item))
                    }
                }
                .card(padding: 14)
            }
        }
    }

    private func isExpanded(_ item: AppItem) -> Binding<Bool> {
        Binding(
            get: { model.expanded.contains(item.id) },
            set: { if $0 { model.expanded.insert(item.id) } else { model.expanded.remove(item.id) } })
    }

    private var footer: some View {
        let chosen = model.selected
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    chosen.isEmpty
                        ? "Nada selecionado"
                        : UninstallText.apps(chosen.count) + ", " + CleanupText.upTo(chosen.reduce(Int64(0)) { $0 + model.size($1) })
                )
                .font(.system(size: 20, weight: .bold))
                Text(chosen.isEmpty ? "Marque o que quiser revisar." : "Você confirma antes de mover.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Verificar de novo") { Task { await model.scan() } }.buttonStyle(CapsuleButtonStyle())
            Button("Desmarcar") { model.clear() }.buttonStyle(CapsuleButtonStyle()).disabled(chosen.isEmpty)
            Button("Conferir") { Task { await model.review() } }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .disabled(chosen.isEmpty)
        }
        .card(padding: 14)
    }
}

private struct UninstallRowView: View {
    let model: UninstallModel
    let item: AppItem
    @Binding var isExpanded: Bool

    private var name: String { DisplayText.printable(item.app.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            if isExpanded { details.padding(.leading, 40).padding(.bottom, 10) }
        }
    }

    private var line: some View {
        let open = model.open.contains(item.id)
        let block = UninstallText.block(item)
        let along = item.leftovers.filter(model.goesAlong)
        return HStack(spacing: 10) {
            Toggle(
                "Escolher \(name)",
                isOn: Binding(get: { model.isSelected(item) }, set: { model.set(item, selected: $0) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!model.canChoose(item))
            AppIcon(path: item.isGone ? nil : item.app.path, side: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(open ? "Aberto agora" : block ?? UninstallText.used(item))
                    .font(.system(size: 11))
                    .foregroundStyle(open || block != nil ? Theme.amber : Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !along.isEmpty {
                Text(UninstallText.leftovers(along.count)).font(.system(size: 11)).foregroundStyle(Theme.secondaryText).fixedSize()
            }
            Text(CleanupText.upTo(model.size(item))).font(.system(size: 13, weight: .semibold)).fixedSize()
            RowButton(
                symbol: isExpanded ? "chevron.up" : "chevron.down",
                label: isExpanded ? "Esconder as sobras de \(name)" : "Ver as sobras de \(name)"
            ) { isExpanded.toggle() }
            if model.waiting.contains(item.id) {
                ProgressView().controlSize(.small).accessibilityLabel("Esperando fechar")
            } else if open {
                Button("Encerrar") { Task { await model.quit(item) } }
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityLabel("Encerrar \(name)")
            } else if item.app.needsFinder, item.app.block == nil, !item.isGone {
                Button("Mostrar no Finder", action: reveal).buttonStyle(CapsuleButtonStyle())
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu { if !item.isGone { Button("Mostrar no Finder", action: reveal) } }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.app.path)])
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.isGone { detail("O app", nil, item.app.path, item.size) { Color.clear } }
            ForEach(item.leftovers) { leftover in
                detail(UninstallText.kind(leftover.kind), UninstallText.doubt(leftover), leftover.path, leftover.size) {
                    Toggle(
                        "Levar \(DisplayText.path(leftover.path))",
                        isOn: Binding(
                            get: { model.goesAlong(leftover) }, set: { model.set(leftover, goesAlong: $0) })
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(item.app.block != nil)
                }
            }
            if item.leftovers.isEmpty {
                Text("Nenhuma sobra encontrada na sua Biblioteca.").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }
            ForEach(Array(item.kept.enumerated()), id: \.offset) { _, kept in
                Text("Fica: \(DisplayText.path(kept.path)) · \(DisplayText.printable(kept.reason))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let cask = item.app.cask {
                Text("Instalado pelo Homebrew como \(cask). Depois de tirar o app, a Faxina mostra o comando que avisa o Homebrew.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
    }

    private func detail(
        _ title: String, _ note: String?, _ path: String, _ size: Int64, @ViewBuilder _ toggle: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            toggle().frame(width: 16, height: 16)
            Text(title).font(.system(size: 12)).frame(width: 130, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayText.path(path)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(Theme.amber) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(DisplayText.size(size)).font(.system(size: 12)).fixedSize()
        }
    }
}

/// The question before anything is moved. It shows `review` and nothing else: what is
/// listed here is what `UninstallModel.confirm` moves.
///
/// "Mover para a Lixeira" has no keyboard shortcut on purpose, and Return is swallowed.
struct UninstallConfirmationView: View {
    let model: UninstallModel
    let review: UninstallReview
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: review.count == 0 ? "Nada para tirar" : "Mover \(CleanupText.upTo(review.size)) para a Lixeira?",
                subtitle: review.count == 0
                    ? "Nada do que você escolheu pode sair agora."
                    : "Na lista: \(JunkText.items(review.count)). Dá para devolver enquanto a Lixeira não for esvaziada.")
            if review.items.flatMap(\.leftovers).contains(where: { UninstallText.mayHoldWork.contains($0.kind) }) {
                Label(
                    "Os dados do app podem ter coisas suas, como projetos, conversas e partidas salvas. "
                        + "Se quiser guardar algo, cancele e desmarque.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(review.items) { item in card(item) }
                    if !review.refused.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ficam como estão (\(review.refused.count))").font(.system(size: 13, weight: .bold))
                            ForEach(Array(review.refused.enumerated()), id: \.offset) { _, refusal in
                                line(refusal.path, DisplayText.printable(refusal.reason))
                            }
                        }
                        .card(padding: 12)
                    }
                }
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button("Mover para a Lixeira") { Task { await model.confirm() } }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
                    .disabled(review.count == 0)
            }
        }
        .padding(28)
        .frame(width: 720, height: 580)
        .foregroundStyle(Theme.text)
        .background(Tone.rose.sheet)
        .preferredColorScheme(.dark)
        .defaultFocus($cancelFocused, true)
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    private func card(_ item: AppItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AppIcon(path: item.isGone ? nil : item.app.path, side: 22)
                Text(DisplayText.printable(item.app.name)).font(.system(size: 14, weight: .bold))
                Spacer(minLength: 4)
                Text(CleanupText.upTo(item.size + item.leftovers.reduce(0) { $0 + $1.size }))
                    .font(.system(size: 13, weight: .semibold))
            }
            if !item.isGone { line(item.app.path, "O app · " + DisplayText.size(item.size)) }
            ForEach(item.leftovers) { leftover in
                line(
                    leftover.path, UninstallText.kind(leftover.kind) + " · " + DisplayText.size(leftover.size),
                    warning: UninstallText.doubt(leftover))
            }
        }
        .card(padding: 14)
    }

    /// The whole path, wrapped and never cut.
    private func line(_ path: String, _ note: String, warning: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(Theme.cardStroke)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(DisplayText.path(path))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(note).font(.system(size: 11)).frame(maxWidth: 240, alignment: .trailing)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let warning { Text("Confira: " + warning).font(.system(size: 11)).foregroundStyle(Theme.amber) }
        }
    }
}

/// What really happened to each item.
struct UninstallDoneView: View {
    let state: AppState
    let review: UninstallReview
    let results: UninstallResults
    let stoppedEarly: Bool

    var body: some View {
        let trashed = results.rows.filter(\.outcome.isDone)
        let kept = UninstallModel.kept(review, results)
        let clean = kept.isEmpty && !stoppedEarly
        VStack(spacing: 14) {
            if clean { Art(name: .clean, side: 110) }
            Text(clean ? "O que você escolheu está na Lixeira" : (trashed.isEmpty ? "Nada foi movido" : "Terminou com pendências"))
                .font(.system(size: 26, weight: .bold))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(trashed, id: \.path) { row in
                        line(row.path, "Na Lixeira · " + DisplayText.size(row.size), "trash.circle.fill", Theme.lavender)
                    }
                    ForEach(Array(kept.enumerated()), id: \.offset) { _, item in
                        line(item.path, DisplayText.printable(item.reason), "minus.circle.fill", Theme.amber)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .card(padding: 14)
            ForEach(results.notes, id: \.self) { note in
                Text(DisplayText.printable(note)).font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
            if let command = UninstallModel.homebrewCommand(review, results) { homebrew(command) }
            if !trashed.isEmpty {
                Text("O espaço só é liberado quando você esvaziar a Lixeira. Teste seus outros apps antes disso.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 10) {
                if !trashed.isEmpty {
                    Button("Abrir a Lixeira") {
                        // Only opens it. Emptying is up to the person, in the Finder.
                        NSWorkspace.shared.open(URL.homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory))
                    }
                }
                if !state.uninstall.pending.isEmpty {
                    Button("Tentar as sobras de novo") { Task { await state.uninstall.reviewPending() } }
                }
                Button("Ver histórico") { state.section = .history }
                Button("Ver os apps") { Task { await state.uninstall.scan() } }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .padding(24)
    }

    private func homebrew(_ command: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("O Homebrew ainda conta com este app. Este comando o desinstala por lá também, com o que mais veio junto:")
                    .font(.system(size: 12))
                Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copiar") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .card(padding: 12)
    }

    private func line(_ path: String, _ note: String, _ icon: String, _ tint: Color) -> some View {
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

/// Why apps are missing from a list.
struct ProtectedAppsNote: View {
    var body: some View {
        Label(
            "A pasta Aplicativos está protegida nos Ajustes, então os apps dela não aparecem aqui.",
            systemImage: "checkmark.shield")
            .font(.system(size: 12))
            .foregroundStyle(Theme.amber)
    }
}
