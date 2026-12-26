import FaxinaCore
import SwiftUI

/// Memory, processor and free space now, and who uses the most.
struct LiveView: View {
    let state: AppState
    @State private var request: MonitorModel.Request?

    private var model: MonitorModel { state.monitor }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                ScreenHeader(title: "Seu Mac, ao vivo")
                Text("Memória e CPU a cada 2 segundos").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize()
            }
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
            }
            HStack(spacing: 12) {
                memoryCard
                cpuCard
                diskCard
            }
            .fixedSize(horizontal: false, vertical: true)
            if let app = model.heaviest { advice(app) }
            table
        }
        .padding(24)
        .whileVisible { await model.watch() }
        .whileVisible {
            while !Task.isCancelled {
                await state.disk.readSpace()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .quitQuestion($request, model: model)
    }

    private var memoryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Memória").font(.system(size: 13, weight: .semibold))
            if let memory = model.memory {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    MonitorNumber(DisplayText.memory(memory.used))
                    Text("de \(DisplayText.memory(memory.total))").font(.system(size: 14, weight: .semibold))
                }
                Spacer(minLength: 0)
                HStack {
                    Text("Pressão de memória").foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Text(MonitorText.pressure(memory.pressure))
                        .fontWeight(.semibold)
                        .foregroundStyle(MonitorText.color(memory.pressure))
                }
                .font(.system(size: 12))
                MonitorBar(
                    share: Double(memory.used) / Double(max(memory.total, 1)),
                    color: MonitorText.color(memory.pressure))
            } else {
                unknown
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var cpuCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CPU").font(.system(size: 13, weight: .semibold))
            if let cpu = model.cpu { MonitorNumber(DisplayText.percent(cpu)) } else { unknown }
            Sparkline(values: model.cpuHistory, limit: MonitorModel.historyLimit)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var diskCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Disco livre").font(.system(size: 13, weight: .semibold))
            if let space = state.disk.space {
                MonitorNumber(DisplayText.size(space.free))
                Spacer(minLength: 0)
                MonitorBar(share: Double(space.used) / Double(max(space.total, 1)), color: Theme.aqua)
                    .accessibilityHidden(true)
                if let earlier = state.battery.earlierSpace {
                    Text(MonitorText.change(from: earlier, to: space.free))
                        .font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                }
            } else {
                unknown
            }
            Button("Ver o que ocupa") { state.section = .diskMap }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.aqua)
        }
        .frame(maxWidth: 200, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 16)
    }

    /// Never a zero in place of what the system did not say.
    private var unknown: some View {
        Text(model.hasRead ? "Não disponível" : "Lendo…").font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
    }

    private func advice(_ app: AppUse) -> some View {
        HStack(spacing: 12) {
            AppIcon(path: app.appPath, side: 30)
            // The name is not written by Faxina: it must not be read as Markdown.
            (Text(verbatim: "\(model.name(app)) usa \(DisplayText.memory(app.memory)).").bold()
                + Text(verbatim: " Se você não está usando, encerrar o app devolve essa memória."))
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
            QuitButton(model: model, app: app, title: "Encerrar app") { request = $0 }
                .buttonStyle(CapsuleButtonStyle())
        }
        .card(padding: 12)
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Quem mais consome").font(.system(size: 15, weight: .bold))
                Spacer()
                Picker("Ordenar por", selection: Bindable(model).order) {
                    ForEach(MonitorModel.Order.allCases.filter { $0 != .energy || model.hasEnergy }) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            AppUseTable(model: model) { request = $0 }
            Text(MonitorText.scope(energy: model.hasEnergy))
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

private struct AppUseTable: View {
    let model: MonitorModel
    let ask: (MonitorModel.Request) -> Void

    var body: some View {
        let apps = model.top(20, by: model.order)
        let most = apps.first.map { MonitorModel.value($0, model.order) } ?? 0
        VStack(spacing: 0) {
            columns(
                app: Text("App"), memory: "Memória", cpu: "CPU", energy: "Energia", action: EmptyView())
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(apps) { app in
                        Theme.cardStroke.frame(height: 1)
                        row(app, most: most)
                    }
                }
            }
        }
        .overlay {
            if apps.isEmpty {
                Text(model.hasRead ? "Não disponível" : "Lendo…").foregroundStyle(Theme.secondaryText)
            }
        }
        .card(padding: 14)
    }

    private func row(_ app: AppUse, most: Double) -> some View {
        let name = model.name(app)
        return columns(
            app: HStack(spacing: 10) {
                AppIcon(path: app.appPath, side: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    MonitorBar(share: most > 0 ? MonitorModel.value(app, model.order) / most : 0, color: Theme.aqua, height: 3)
                        .frame(maxWidth: 260)
                        .accessibilityHidden(true)
                }
            },
            memory: DisplayText.memory(app.memory),
            cpu: app.cpu.map { DisplayText.percent($0, decimals: 1) } ?? "…",
            energy: app.energy.map(MonitorText.share) ?? "…",
            action: QuitButton(model: model, app: app, title: "Encerrar", ask: ask).buttonStyle(.plain))
            .font(.system(size: 12))
            .padding(.vertical, 7)
            .help(app.appPath.map(DisplayText.path) ?? name)
    }

    private func columns(app: some View, memory: String, cpu: String, energy: String, action: some View) -> some View {
        HStack(spacing: 12) {
            app.frame(maxWidth: .infinity, alignment: .leading)
            Text(memory).fontWeight(.semibold).frame(width: 74, alignment: .trailing)
                .accessibilityLabel("Memória, \(memory)")
            Text(cpu).frame(width: 60, alignment: .trailing).accessibilityLabel("CPU, \(cpu)")
            if model.hasEnergy {
                Text(energy).frame(width: 60, alignment: .trailing).accessibilityLabel("Energia, \(energy)")
            }
            // Holds its place in the rows without a button.
            Color.clear.frame(width: 70, height: 1).overlay(alignment: .trailing) { action.fixedSize() }
        }
        .monospacedDigit()
    }
}
