import AppKit
import FaxinaCore
import SwiftUI

/// The panel under the icon in the menu bar. Reads only while it is open.
public struct MenuPanel: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Visão geral"
        case memory = "Memória"
        case energy = "Energia"
        case network = "Rede"
        var id: Self { self }

        /// The screen with the rest of it.
        var screen: Screen? {
            switch self {
            case .overview: nil
            case .memory: .live
            case .energy: .battery
            case .network: .network
            }
        }
    }

    let state: AppState
    /// Brings the window to the front.
    let openWindow: () -> Void
    @State var tab = Tab.overview
    @State var request: MonitorModel.Request?

    private var monitor: MonitorModel { state.monitor }

    public init(state: AppState, openWindow: @escaping () -> Void) {
        self.state = state
        self.openWindow = openWindow
    }

    init(state: AppState, tab: Tab, request: MonitorModel.Request? = nil) {
        self.init(state: state, openWindow: {})
        _tab = State(initialValue: tab)
        _request = State(initialValue: request)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let request {
                question(request)
            } else {
                Picker("Mostrar", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    // The usual size does not fit in the margins.
                    .controlSize(.small)
                    .labelsHidden()
                content
                    .frame(maxWidth: .infinity, minHeight: 268, maxHeight: .infinity, alignment: .top)
                    // Each tab starts and stops its own readings.
                    .id(tab)
            }
            footer
        }
        .padding(16)
        .frame(width: 372, height: 500)
        .background(Backdrop())
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .whileVisible {
            // A question from another time is about apps that may have changed.
            request = nil
            await state.disk.readSpace()
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Espaço livre").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                if let space = state.disk.space {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        MonitorNumber(DisplayText.size(space.free))
                        Text("de \(DisplayText.size(space.total))").font(.system(size: 13))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    MonitorBar(share: Double(space.used) / Double(max(space.total, 1)), color: Theme.lavender)
                        .accessibilityHidden(true)
                } else {
                    Text("Não disponível").font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            Art(name: .broom, side: 64)
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .overview: OverviewTab(state: state)
        case .memory: MemoryTab(model: monitor) { request = $0 }
        case .energy: EnergyTab(state: state) { request = $0 }
        case .network: NetworkTab(model: state.network)
        }
    }

    /// Here and not in an alert: a second window would close the panel.
    private func question(_ request: MonitorModel.Request) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AppIcon(path: request.app.appPath, side: 34)
                Text(verbatim: MonitorText.question(request.name)).font(.system(size: 16, weight: .bold)).lineLimit(2)
            }
            Text(verbatim: MonitorText.consequence(request)).font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancelar") { self.request = nil }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Encerrar") {
                    self.request = nil
                    Task { await monitor.quit(request) }
                }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .card(padding: 16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                wide(tab.screen == nil ? "Abrir Faxina" : "Ver tudo na Faxina") { show(tab.screen) }
                if tab == .overview { scan }
            }
            HStack {
                if state.waitingCount > 0 {
                    let count = state.waitingCount
                    Button { show(.alerts) } label: {
                        Label(count == 1 ? "Ver 1 alerta" : "Ver \(count) alertas", systemImage: "bell.fill")
                            .fontWeight(.semibold).foregroundStyle(Theme.amber)
                    }
                    Spacer()
                }
                Button("Sair da Faxina") { NSApp.terminate(nil) }
            }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder private var scan: some View {
        if state.smart.isScanning {
            wide("Acompanhar", prominent: true) { show(.smartScan) }
        } else if case .results = state.smart.phase {
            wide("Ver resultado", prominent: true) { show(.smartScan) }
        } else {
            wide("Verificar", prominent: true) {
                // The folders to look in are chosen there.
                if state.showingOnboarding { show(nil) } else { Task { await state.smart.scan() } }
            }
            .disabled(state.isActing)
        }
    }

    private func wide(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(CapsuleButtonStyle(prominent: prominent))
    }

    private func show(_ screen: Screen?) {
        if let screen { state.section = screen }
        openWindow()
    }
}

private struct OverviewTab: View {
    let state: AppState

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                card("Memória", state.monitor.memory.map { DisplayText.percent(Double($0.used) / Double(max($0.total, 1))) },
                    isRead: state.monitor.hasReadTotals) {
                    let pressure = state.monitor.memory?.pressure
                    Text("Pressão \(MonitorText.pressure(pressure).lowercased())")
                        .foregroundStyle(pressure == .normal || pressure == nil ? Theme.secondaryText : MonitorText.color(pressure))
                }
                card("CPU", state.monitor.cpu.map { DisplayText.percent($0) }, isRead: state.monitor.hasReadTotals) {
                    Text("Uso agora")
                }
            }
            HStack(spacing: 8) {
                card("Bateria", state.battery.charge.map { "\($0.percent)%" }, isRead: state.battery.hasReadCharge,
                    missing: "Sem bateria") {
                    if state.battery.charge != nil { Text(BatteryText.time(state.battery.charge)) }
                }
                card("Rede", state.network.rate.map { NetworkText.speed($0.received) }, isRead: state.network.hasReadTotal) {
                    Text("Recebendo")
                }
            }
            Text(MenuBarText.lastScan(state.smart))
                .font(.system(size: 12))
                .lineLimit(4)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .card(padding: 14)
        }
        .whileVisible { await state.monitor.watchTotals() }
        .whileVisible { await state.battery.watchCharge() }
        .whileVisible { await state.network.watchTotal() }
    }

    private func card(
        _ title: String, _ value: String?, isRead: Bool, missing: String = "Não disponível",
        @ViewBuilder detail: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let value {
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(Theme.text)
                detail()
            } else {
                Text(isRead ? missing : "Lendo…").font(.system(size: 14))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
        .card(padding: 14)
        .accessibilityElement(children: .combine)
    }
}

/// An app that did not close when asked.
private struct MonitorNotice: View {
    let model: MonitorModel

    var body: some View {
        if let message = model.errorMessage {
            HStack(alignment: .top, spacing: 8) {
                Text(message).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fechar aviso")
            }
            .card(padding: 10)
        }
    }
}

/// Icon, name and what it uses. The button only for what Faxina closes.
private struct AppLines: View {
    let model: MonitorModel
    let order: MonitorModel.Order
    let value: (AppUse) -> String
    let ask: (MonitorModel.Request) -> Void

    var body: some View {
        // With a notice above, the last one would not fit.
        let apps = model.top(model.errorMessage == nil ? 5 : 4, by: order).filter { MonitorModel.value($0, order) > 0 }
        VStack(spacing: 0) {
            if apps.isEmpty {
                Text(!model.hasRead ? "Lendo…" : model.apps.isEmpty ? "Não disponível" : "Nenhum app gastando agora.")
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(apps) { app in
                HStack(spacing: 8) {
                    AppIcon(path: app.appPath, side: 22)
                    Text(verbatim: model.name(app)).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(value(app)).fontWeight(.semibold).monospacedDigit()
                    Color.clear.frame(width: 58, height: 1).overlay(alignment: .trailing) {
                        QuitButton(model: model, app: app, title: "Encerrar", ask: ask)
                            .buttonStyle(.plain).foregroundStyle(Theme.lavender).fixedSize()
                    }
                }
                .frame(height: 32)
                Theme.cardStroke.frame(height: 1)
            }
        }
        .font(.system(size: 12))
    }
}

private struct MemoryTab: View {
    let model: MonitorModel
    let ask: (MonitorModel.Request) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let memory = model.memory {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(DisplayText.memory(memory.used)) de \(DisplayText.memory(memory.total))")
                        .font(.system(size: 16, weight: .bold)).monospacedDigit()
                    Spacer()
                    Text("Pressão \(MonitorText.pressure(memory.pressure).lowercased())")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MonitorText.color(memory.pressure))
                }
                .accessibilityElement(children: .combine)
                MonitorBar(
                    share: Double(memory.used) / Double(max(memory.total, 1)), color: MonitorText.color(memory.pressure))
            } else {
                Text(model.hasReadTotals ? "Não disponível" : "Lendo…").foregroundStyle(Theme.secondaryText)
            }
            MonitorNotice(model: model)
            AppLines(model: model, order: .memory, value: { DisplayText.memory($0.memory) }, ask: ask)
        }
        .whileVisible { await model.watch() }
    }
}

private struct EnergyTab: View {
    let state: AppState
    let ask: (MonitorModel.Request) -> Void

    private var model: MonitorModel { state.monitor }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let charge = state.battery.charge {
                    Text("\(charge.percent)% de carga").font(.system(size: 16, weight: .bold)).monospacedDigit()
                    Spacer()
                    Text(BatteryText.time(charge)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.lime)
                } else {
                    Text(state.battery.hasReadCharge ? "Este Mac não tem bateria" : "Lendo…")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            MonitorNotice(model: model)
            if model.hasRead, !model.hasEnergy {
                Text("Este Mac não informa a energia de cada app.").font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                Text("Parte do que os seus apps gastam agora").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                AppLines(model: model, order: .energy, value: { $0.energy.map(MonitorText.share) ?? "…" }, ask: ask)
            }
        }
        .whileVisible { await model.watch() }
        .whileVisible { await state.battery.watchCharge() }
    }
}

private struct NetworkTab: View {
    let model: NetworkModel

    var body: some View {
        let apps = model.top(5, by: .received)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                speed("arrow.down", "Recebendo", model.rate?.received)
                speed("arrow.up", "Enviando", model.rate?.sent)
            }
            if apps.isEmpty {
                Text(NetworkText.empty(model)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            } else {
                Text(model.isMissingApps ? "Por app: não disponível agora" : "Por app, média de \(model.seconds) segundos")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            VStack(spacing: 0) {
                ForEach(apps) { app in
                    HStack(spacing: 8) {
                        AppIcon(path: app.appPath, side: 22)
                        Text(verbatim: DisplayText.printable(app.name)).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        amount(app, .received, "Recebendo")
                        amount(app, .sent, "Enviando")
                    }
                    .frame(height: 32)
                    Theme.cardStroke.frame(height: 1)
                }
            }
            .font(.system(size: 12))
        }
        .whileVisible { await model.watch() }
    }

    private func speed(_ icon: String, _ title: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            Text(value.map(NetworkText.speed) ?? (model.hasReadTotal ? "Não disponível" : "Lendo…"))
                .font(.system(size: 16, weight: .bold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func amount(_ app: NetworkModel.AppFlow, _ direction: NetworkModel.Direction, _ title: String) -> some View {
        let text = NetworkText.speed(of: app, direction, in: model)
        return Text(text.shown).monospacedDigit().frame(width: 74, alignment: .trailing)
            .accessibilityLabel("\(title), \(text.spoken)")
    }
}
