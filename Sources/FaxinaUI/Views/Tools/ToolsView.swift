import AppKit
import FaxinaCore
import SwiftUI

/// "Caches e Git LFS": one screen per phase of `ToolsModel`.
struct ToolsView: View {
    let state: AppState

    private var model: ToolsModel { state.tools }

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
                ToolsConfirmationView(model: model, review: review)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            start
        case .scanning:
            CleanupProgressView(title: "Perguntando a cada ferramenta…", progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Simulando de novo o que você escolheu…", progress: "") { model.cancel() }
        case .results, .confirming:
            if let found = model.found { ToolsResultsView(model: model, found: found) }
        case .cleaning:
            VStack(spacing: 0) {
                CleanupProgressView(title: "Limpando…", progress: model.progress, cancel: nil)
                Button(model.isStopping ? "Parando depois deste comando…" : "Parar depois deste") { model.stop() }
                    .buttonStyle(CapsuleButtonStyle())
                    .disabled(model.isStopping)
            }
        case .done(let review, let results, let stoppedEarly):
            ToolsDoneView(state: state, review: review, results: results, stoppedEarly: stoppedEarly)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Caches e Git LFS",
                subtitle: "Homebrew, npm, pnpm, uv e arquivos antigos do Git LFS nas suas pastas de projetos. "
                    + "Quem limpa é o comando de cada ferramenta, depois da sua confirmação.")
            Spacer(minLength: 0)
            Image(systemName: "terminal")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Theme.lavender)
                .accessibilityHidden(true)
            Text("Verificar só pergunta e simula. Nada é removido e nada usa a internet.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") { Task { await model.scan() } }
        }
        .padding(24)
    }

    private var confirming: Binding<Bool> {
        let model = state.tools
        return Binding(
            get: { if case .confirming = model.phase { true } else { false } },
            set: { shown in
                if !shown, case .confirming = model.phase { model.cancel() }
            })
    }
}

enum ToolText {
    static func name(_ item: ToolItem) -> String {
        switch item.tool {
        case .homebrew: "Homebrew"
        case .npm: "npm"
        case .pnpm: "pnpm"
        case .uv: "uv"
        case .gitLFS: DisplayText.printable((item.directory as NSString).lastPathComponent)
        }
    }

    /// The folder, for what may have the same name as another.
    static func place(_ item: ToolItem) -> String? {
        item.tool == .gitLFS ? DisplayText.path(item.directory) : nil
    }

    /// What goes, and what it costs to get it back.
    static func detail(_ item: ToolItem) -> String {
        switch item.tool {
        case .homebrew:
            switch item.oldVersions.count {
            case 0: "Downloads antigos"
            case 1: "Downloads antigos e 1 versão antiga de programa"
            default: "Downloads antigos e \(item.oldVersions.count) versões antigas de programas"
            }
        case .npm: "Todo o cache. O npm baixa de novo quando precisar"
        case .pnpm: "Só os pacotes que nenhum projeto encontrado pelo pnpm usa"
        case .uv: "Só o que o uv não usa mais"
        case .gitLFS:
            item.removals.count == 1 ? "1 arquivo antigo" : "\(item.removals.count) arquivos antigos"
        }
    }

    /// The command and, for Git LFS, where.
    static func ran(_ item: ToolItem) -> String {
        item.command + (place(item).map { " · na pasta " + $0 } ?? "")
    }

    static func size(_ item: ToolItem) -> String {
        item.size.map(CleanupText.upTo) ?? "parte de \(DisplayText.size(item.folderSize))"
    }

    /// Only of what is known beforehand.
    static func total(_ items: [ToolItem]) -> String {
        let known = items.compactMap(\.size)
        if known.isEmpty { return items.isEmpty ? "Nada escolhido" : "Sem estimativa" }
        return CleanupText.upTo(known.reduce(0, +))
    }

    static func choice(_ items: [ToolItem]) -> String {
        let unknown = items.filter { $0.size == nil }.map(name)
        return "Na escolha: \(commands(items.count))."
            + (unknown.isEmpty
                ? " Você vê cada um antes de confirmar."
                : " Quanto sai do \(unknown.joined(separator: " e do ")), só depois de limpar.")
    }

    static func nothing(_ found: ToolScanResult) -> String {
        found.skipped.isEmpty
            ? "Nenhuma das ferramentas instaladas tem mais de 1 MB para liberar, e nenhum projeto tem arquivos antigos do Git LFS."
            : "Parte ficou de fora da verificação. Veja o motivo em Ignorados."
    }

    static func commands(_ count: Int) -> String { count == 1 ? "1 comando" : "\(count) comandos" }

    /// What the person has to know before saying yes.
    static func warning(_ item: ToolItem) -> String? {
        switch item.tool {
        case .homebrew:
            item.oldVersions.isEmpty
                ? nil
                : "Remove também as versões antigas, que em geral não dá para instalar de novo. A versão em uso de cada "
                    + "programa fica. Exceções definidas só no seu terminal não valem aqui."
        case .npm: "Depois disto, instalar um pacote usa a internet de novo."
        case .pnpm: "Também saem os pacotes de projetos que mudaram de pasta ou estão em um disco desconectado; o pnpm baixa de "
                + "novo ao instalar. Não use o pnpm enquanto limpa."
        case .uv: nil
        case .gitLFS:
            "Usa a internet: pergunta a \(DisplayText.printable(item.server ?? "")) se tem uma cópia de cada arquivo. "
                + "Se faltar alguma, o Git LFS não apaga nada."
        }
    }
}

private struct ToolsResultsView: View {
    let model: ToolsModel
    let found: ToolScanResult

    var body: some View {
        if found.items.isEmpty {
            EmptyState(
                art: .nothing, title: "Nada para limpar",
                detail: ToolText.nothing(found)
            ) {
                HStack(spacing: 10) {
                    CleanupSkippedButton(skipped: found.skipped)
                    rescan
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Caches e Git LFS", subtitle: "Nada vem marcado. Cada item é limpo pelo comando da própria ferramenta.")
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        card(
                            "Caches de ferramentas", "O que elas baixaram e, no Homebrew, versões antigas de programas.",
                            found.items.filter { $0.tool != .gitLFS })
                        card(
                            "Git LFS", "Arquivos de versões antigas dos seus projetos, que o servidor também guarda. "
                                + "O servidor é consultado antes de apagar.",
                            found.items.filter { $0.tool == .gitLFS })
                    }
                }
                footer
            }
            .padding(24)
        }
    }

    @ViewBuilder private func card(_ title: String, _ detail: String, _ items: [ToolItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                ForEach(items) { item in
                    Divider().overlay(Theme.cardStroke)
                    row(item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 16)
        }
    }

    private func row(_ item: ToolItem) -> some View {
        let model = model
        let name = ToolText.name(item)
        return HStack(spacing: 10) {
            Toggle(
                "Escolher \(ToolText.place(item) ?? name)",
                isOn: Binding(get: { model.isSelected(item) }, set: { model.set(item, selected: $0) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(systemName: item.tool == .gitLFS ? "arrow.triangle.branch" : "terminal")
                .font(.system(size: 18))
                .foregroundStyle(Theme.lavender)
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(ToolText.detail(item)).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                if let place = ToolText.place(item) {
                    Text(place)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ToolText.size(item)).font(.system(size: 13, weight: .semibold)).fixedSize()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(DisplayText.path(item.folder))
        .contextMenu {
            Button("Mostrar no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.folder)])
            }
        }
    }

    private var footer: some View {
        let chosen = model.selectedItems
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ToolText.total(chosen)).font(.system(size: 20, weight: .bold))
                Text(ToolText.choice(chosen))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CleanupSkippedButton(skipped: found.skipped)
            rescan
            Button("Conferir limpeza") { Task { await model.review() } }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .disabled(chosen.isEmpty)
        }
        .card(padding: 14)
    }

    private var rescan: some View {
        Button("Verificar de novo") { Task { await model.scan() } }.buttonStyle(CapsuleButtonStyle())
    }
}

/// The question before any command runs: each one exactly as it will run.
///
/// "Executar agora" has no keyboard shortcut on purpose, and Return is swallowed.
struct ToolsConfirmationView: View {
    let model: ToolsModel
    let review: ToolReview
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: review.items.isEmpty
                    ? "Nada para limpar" : "Executar \(ToolText.commands(review.items.count))?",
                subtitle: review.items.isEmpty
                    ? "Nada do que você escolheu pode ser limpo agora."
                    : "Os arquivos são apagados de vez por estes comandos, sem passar pela Lixeira.")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(review.items) { panel($0) }
                    if !review.refused.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ficam como estão (\(review.refused.count))").font(.system(size: 13, weight: .bold))
                            ForEach(review.refused, id: \.path) { refused in
                                Text(DisplayText.path(refused.path)).font(.system(size: 11, design: .monospaced))
                                Text(DisplayText.printable(refused.reason)).font(.system(size: 11))
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(padding: 14)
                    }
                }
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancelar") { model.cancel() }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button("Executar agora") { Task { await model.confirm() } }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
                    .disabled(review.items.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 720, height: 580)
        .foregroundStyle(Theme.text)
        .background(Tone.purple.sheet)
        .preferredColorScheme(.dark)
        .defaultFocus($cancelFocused, true)
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    private func panel(_ item: ToolItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(ToolText.name(item)).font(.system(size: 14, weight: .bold))
                Spacer(minLength: 4)
                Text(ToolText.size(item)).font(.system(size: 13, weight: .semibold))
            }
            Text(DisplayText.printable(item.command))
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            if let place = ToolText.place(item) {
                Text("Na pasta " + place).font(.system(size: 11, design: .monospaced))
            }
            Text(ToolText.detail(item) + ".").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            if let warning = ToolText.warning(item) {
                Label(warning, systemImage: item.tool == .gitLFS ? "network" : "info.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.amber)
            }
            if item.tool == .homebrew {
                let old = Set(item.oldVersions)
                if !old.isEmpty {
                    Text("Versões antigas (\(old.count))").font(.system(size: 12, weight: .semibold))
                    paths(item.oldVersions)
                }
                DisclosureGroup("Ver downloads e outros arquivos (\(item.removals.count - old.count))") {
                    paths(item.removals.filter { !old.contains($0) }).padding(.top, 6)
                }
                .font(.system(size: 12))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private func paths(_ paths: [String]) -> some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(paths, id: \.self) {
                Text(DisplayText.path($0)).font(.system(size: 11, design: .monospaced))
            }
        }
    }
}

/// What each command really did.
struct ToolsDoneView: View {
    let state: AppState
    let review: ToolReview
    let results: [ToolResult]
    let stoppedEarly: Bool

    var body: some View {
        let pending = Self.pending(review, results)
        let clean = pending.isEmpty && !stoppedEarly
        let freed = results.reduce(Int64(0)) { $0 + $1.freed }
        VStack(spacing: 14) {
            if clean { Art(name: .clean, side: 110) }
            Text(clean ? "Limpeza concluída" : (freed == 0 ? "Nada foi liberado" : "Terminou com pendências"))
                .font(.system(size: 26, weight: .bold))
            Text(freed == 0 ? "Nenhum espaço liberado" : "\(DisplayText.size(freed)) a menos nestas pastas")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(results.filter { $0.outcome == .cleaned }, id: \.item.id) {
                        row(
                            ToolText.name($0.item), ToolText.ran($0.item), "Liberou " + DisplayText.size($0.freed),
                            "checkmark.circle.fill", Theme.lavender)
                    }
                    ForEach(pending, id: \.id) {
                        row($0.name, $0.detail, $0.reason, "minus.circle.fill", Theme.amber)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .card(padding: 14)
            HStack(spacing: 10) {
                Button("Ver histórico") { state.section = .history }
                Button("Verificar de novo") { Task { await state.tools.scan() } }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .padding(24)
    }

    struct Pending: Equatable {
        var id: String
        var name: String
        var detail: String
        var reason: String
    }

    /// Everything chosen that did not end well, or did not run at all.
    static func pending(_ review: ToolReview, _ results: [ToolResult]) -> [Pending] {
        let failed = results.compactMap { result -> Pending? in
            let reason: String
            switch result.outcome {
            case .cleaned: return nil
            case .refused(let text): reason = text
            case .failed(let text):
                reason = text + (result.freed > 0 ? " Antes disso, liberou \(DisplayText.size(result.freed))." : "")
            }
            return Pending(
                id: result.item.id, name: ToolText.name(result.item), detail: ToolText.ran(result.item), reason: reason)
        }
        let missed = review.items.dropFirst(results.count).map {
            Pending(
                id: $0.id, name: ToolText.name($0), detail: ToolText.ran($0),
                reason: "Não executado: a limpeza parou antes.")
        }
        return failed + missed
            + review.refused.map {
                Pending(id: "refused:" + $0.path, name: DisplayText.path($0.path), detail: "", reason: $0.reason)
            }
    }

    private func row(_ name: String, _ detail: String, _ note: String, _ icon: String, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 13, weight: .semibold))
                if !detail.isEmpty {
                    Text(DisplayText.printable(detail))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .textSelection(.enabled)
                }
                Text(DisplayText.printable(note)).font(.system(size: 12, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}
