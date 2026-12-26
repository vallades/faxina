import AppKit
import FaxinaCore
import SwiftUI

/// "Atualizações": says who will be asked, asks, and leads to where each app updates.
struct UpdatesView: View {
    let state: AppState

    private var model: UpdatesModel { state.updates }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            Group {
                switch model.phase {
                case .idle: start
                case .searching:
                    CleanupProgressView(title: "Procurando versões novas…", progress: model.progress) { model.cancel() }
                case .results(let date): results(date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Before asking

    private var start: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScreenHeader(
                title: "Atualizações",
                subtitle: "Mostra quais apps têm versão nova e de onde ela vem. A Faxina não baixa nem instala nada.")
            VStack(alignment: .leading, spacing: 12) {
                if model.hasNews {
                    Label("Seus apps mudaram desde a última vez. Confira a lista e clique em Procurar.", systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.amber)
                }
                if model.preview?.isProtected == true { ProtectedAppsNote() }
                Text("Procurar usa a internet. Quem é consultado e o que fica sabendo:").font(.system(size: 14, weight: .bold))
                if let preview = model.preview {
                    ForEach(UpdateText.asked(preview), id: \.title) { asked in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: asked.icon).frame(width: 22).foregroundStyle(Theme.coral)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(asked.title).font(.system(size: 13, weight: .semibold))
                                Text(asked.detail).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !preview.hosts.isEmpty {
                        DisclosureGroup("Ver os endereços (\(preview.hosts.count))") {
                            ScrollView {
                                Text(preview.hosts.map(DisplayText.printable).joined(separator: "\n"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 130)
                        }
                        .font(.system(size: 12))
                    }
                } else if model.errorMessage == nil {
                    ProgressView().controlSize(.small)
                }
                Text(
                    "Todos veem o endereço de internet deste Mac, como em qualquer acesso. A Faxina não diz quem ela é nem quem é você, "
                        + "só procura quando você clica e não guarda o resultado.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 18)
            Spacer(minLength: 0)
            RoundButton(title: "Procurar") { Task { await model.search() } }
                .disabled(model.preview == nil)
                .opacity(model.preview == nil ? 0.5 : 1)
                .frame(maxWidth: .infinity)
        }
        .padding(24)
        .task { await model.readPreview() }
    }

    // MARK: - After

    private func results(_ date: Date) -> some View {
        let outdated = model.outdated
        return VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Atualizações",
                subtitle: UpdateText.summary(outdated.count, unanswered: model.unanswered)
                    + " Procurado às \(date.formatted(date: .omitted, time: .shortened)).")
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { item in
                        if item.id != model.items.first?.id { Divider().overlay(Theme.cardStroke) }
                        UpdateRow(item: item)
                    }
                    if model.items.isEmpty {
                        Text("Nenhum app para verificar.").foregroundStyle(Theme.secondaryText)
                    }
                }
                .card(padding: 14)
            }
            HStack(spacing: 12) {
                if let command = model.command {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tudo do Homebrew de uma vez, no Terminal:").font(.system(size: 12))
                        Text(command).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.tail).help(command)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copiar comando") { UpdateRow.copy(command) }.buttonStyle(CapsuleButtonStyle())
                } else {
                    Spacer()
                }
                Button("Procurar de novo") { Task { await model.search() } }.buttonStyle(CapsuleButtonStyle())
            }
            .card(padding: 14)
        }
        .padding(24)
    }
}

private struct UpdateRow: View {
    let item: UpdateItem

    var body: some View {
        HStack(spacing: 12) {
            if let path = item.path {
                AppIcon(path: path, side: 30)
            } else {
                Image(systemName: "terminal").frame(width: 30, height: 30).foregroundStyle(Theme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayText.printable(item.name)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(UpdateText.source(item)).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(UpdateText.status(item))
                .font(.system(size: 12, weight: isOutdated ? .semibold : .regular))
                .foregroundStyle(isOutdated ? Theme.text : Theme.secondaryText)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .trailing)
            if isOutdated { button }
        }
        .padding(.vertical, 9)
    }

    private var isOutdated: Bool { if case .outdated = item.status { true } else { false } }

    @ViewBuilder private var button: some View {
        switch item.source {
        case .appStore:
            Button("Abrir a App Store") { NSWorkspace.shared.open(UpdateText.appStore) }.buttonStyle(CapsuleButtonStyle())
        case .feed:
            if let path = item.path {
                Button("Abrir o app") {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init()) { _, _ in }
                }
                .buttonStyle(CapsuleButtonStyle())
                .help("O app se atualiza sozinho: procure por Atualizações no menu dele.")
            }
        case .homebrew:
            if let command = UpdateChecker.command([item]) {
                Button("Copiar comando") { Self.copy(command) }.buttonStyle(CapsuleButtonStyle())
            }
        case .none:
            EmptyView()
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum UpdateText {
    /// The page of updates. Fixed here: no address comes from an answer.
    static let appStore = URL(string: "macappstore://showUpdatesPage")!

    static func summary(_ new: Int, unanswered: Int) -> String {
        let found = new == 0 ? "Nenhuma versão nova encontrada." : new == 1 ? "1 versão nova." : "\(new) versões novas."
        guard unanswered > 0 else { return found }
        return found + (unanswered == 1 ? " 1 app ficou sem resposta." : " \(unanswered) apps ficaram sem resposta.")
    }

    struct Asked { var title: String, detail: String, icon: String }

    static func asked(_ preview: UpdateChecker.Preview) -> [Asked] {
        var list: [Asked] = []
        if preview.appStore > 0 {
            list.append(
                Asked(
                    title: "Apple", detail: "Quais apps da App Store você tem (\(preview.appStore)) e o país do seu Mac.",
                    icon: "bag"))
        }
        if !preview.hosts.isEmpty {
            list.append(
                Asked(
                    title: "Os fabricantes dos apps",
                    detail: "Que alguém procura a versão mais nova do app deles. O endereço é o que está dentro de cada app, "
                        + "e pode encaminhar a pergunta para outro servidor.",
                    icon: "shippingbox"))
        }
        if preview.usesHomebrew {
            list.append(
                Asked(
                    title: "Homebrew",
                    detail: "Que o seu Homebrew baixou a lista de versões, com a versão dele, a do macOS e o processador. "
                        + "Quem compara é o seu Mac.",
                    icon: "terminal"))
        }
        if preview.silent > 0 {
            list.append(
                Asked(
                    title: "Ninguém, sobre " + UninstallText.apps(preview.silent),
                    detail: "Não dizem onde ver se há versão nova, ou o endereço não é seguro. A lista mostra só a versão instalada.", icon: "questionmark.circle"))
        }
        return list
    }

    static func source(_ item: UpdateItem) -> String {
        let version = item.installed.isEmpty ? "" : "Versão " + DisplayText.printable(item.installed)
        let source: String? =
            switch item.source {
            case .appStore: "App Store"
            case .feed(let host): DisplayText.printable(host)
            case .homebrew(_, let isCask): isCask ? "Homebrew" : "Homebrew, linha de comando"
            case .none: nil
            }
        return [version, source ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func status(_ item: UpdateItem) -> String {
        switch item.status {
        case .outdated(let version): "Nova: " + version
        case .needsSystem(let version): "\(version) pede um macOS mais novo"
        case .current: "Em dia"
        case .notListed: "O Homebrew não aponta versão nova"
        case .unknown(let reason): "Não verificado: " + DisplayText.printable(reason)
        }
    }
}
