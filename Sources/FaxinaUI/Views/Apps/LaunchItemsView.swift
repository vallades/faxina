import AppKit
import FaxinaCore
import SwiftUI

/// "Itens de início": what starts with the Mac.
struct LaunchItemsView: View {
    let state: AppState

    private var model: LaunchItemsModel { state.launchItems }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Itens de início",
                subtitle: "O que abre junto com o Mac ou de tempos em tempos. Desligar não apaga nada, e dá para religar aqui.")
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
            }
            if let note = model.note {
                Label(DisplayText.printable(note), systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(Theme.amber)
            }
            if model.found == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        mine
                        settings
                        others("Para todos os usuários", model.items(.everyone))
                        others("Serviços do sistema", model.items(.system))
                        skipped
                    }
                }
            }
        }
        .padding(24)
        .whileVisible {
            while !Task.isCancelled {
                await model.read()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .alert(
            "Desligar \(model.asking.map { DisplayText.printable($0.label) } ?? "")?",
            isPresented: Binding(get: { model.asking != nil }, set: { if !$0 { model.asking = nil } }),
            presenting: model.asking
        ) { item in
            Button("Cancelar", role: .cancel) { model.asking = nil }
            Button("Desligar") { Task { await model.turnOff(item) } }
        } message: { item in
            Text(
                (item.isRunning ? "Ele está rodando e vai parar agora. " : "")
                    + "O app que depende dele pode deixar de fazer algo em segundo plano, como atualizar ou sincronizar. "
                    + "Nenhum arquivo é apagado.")
        }
    }

    private var mine: some View {
        let items = model.items(.mine)
        return section("Seus") {
            if items.isEmpty { empty }
            ForEach(items) { item in
                if item.id != items.first?.id { Divider().overlay(Theme.cardStroke) }
                LaunchItemRow(item: item) {
                    if model.changing == item.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Toggle(
                            "Ligar \(DisplayText.printable(item.label))",
                            isOn: Binding(
                                get: { item.isOn == true && !item.isBlocked },
                                set: { on in Task { await model.toggle(item, on: on) } })
                        )
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .disabled(!model.canSwitch(item))
                    }
                }
            }
            Text("Um app pode religar o próprio item quando você o abre.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private var settings: some View {
        HStack(spacing: 12) {
            Text("Os apps que abrem no início e os itens registrados direto no macOS só aparecem nos Ajustes do Sistema.")
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Abrir Itens de Início") { model.openSettings() }.buttonStyle(CapsuleButtonStyle())
        }
        .card(padding: 14)
    }

    @ViewBuilder private func others(_ title: String, _ items: [LaunchItem]) -> some View {
        if !items.isEmpty {
            section(title + " (só leitura)") {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider().overlay(Theme.cardStroke) }
                    LaunchItemRow(item: item) { EmptyView() }
                }
            }
        }
    }

    @ViewBuilder private var skipped: some View {
        if let skipped = model.found?.skipped, !skipped.isEmpty { CleanupSkippedButton(skipped: skipped) }
    }

    private var empty: some View {
        Text("Nenhum agente na sua pasta.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 14, weight: .bold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

private struct LaunchItemRow<Trailing: View>: View {
    let item: LaunchItem
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(path: app, side: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayText.printable(item.label)).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(item.program.map(DisplayText.path) ?? "O arquivo não diz o caminho do programa")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.program.map(DisplayText.path) ?? "")
                Text(LaunchText.status(item)).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                ForEach(LaunchText.warnings(item), id: \.self) { warning in
                    Text(warning).font(.system(size: 11)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RowButton(symbol: "folder", label: "Mostrar no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
            trailing
        }
    }

    /// The app that has the program inside.
    private var app: String? {
        guard let program = item.program, let end = program.range(of: ".app/") else { return nil }
        return String(program[..<end.lowerBound]) + ".app"
    }
}

enum LaunchText {
    static func status(_ item: LaunchItem) -> String {
        let start = switch item.start {
        case .withTheMac: "Abre com o Mac"
        case .fromTimeToTime: "Abre de tempos em tempos"
        case .whenAsked: "Abre quando algo pede"
        }
        if item.isOn == false { return item.isRunning ? "Desligado · rodando até você sair ou reiniciar" : "Desligado" }
        return item.isRunning ? start + " · rodando agora" : start
    }

    static func warnings(_ item: LaunchItem) -> [String] {
        var warnings: [String] = []
        if item.isOrphan { warnings.append("O programa não existe mais. Deve ser sobra de um app removido.") }
        if item.isBlocked { warnings.append("Desligado nos Ajustes do Sistema. Só dá para ligar por lá.") }
        switch item.lock {
        case .sharedLabel?: warnings.append("Outro item usa o mesmo nome, então a Faxina não mexe.")
        case .systemLabel?: warnings.append("Usa um nome do sistema, mas está na sua pasta. Confira de onde veio.")
        case .strangeLabel?: warnings.append("O nome tem caracteres estranhos, então a Faxina não mexe.")
        case .unsure?:
            warnings.append("Um arquivo que a Faxina não conseguiu ler pode usar o mesmo nome, então ela não mexe.")
        case .notMine?, nil: break
        }
        return warnings
    }
}
