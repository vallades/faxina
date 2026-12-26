import FaxinaCore
import SwiftUI

/// How much is coming and going now, and by which app.
struct NetworkView: View {
    let state: AppState

    private var model: NetworkModel { state.network }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Rede agora", subtitle: NetworkText.privacy)
            HStack(spacing: 12) {
                card(.received, icon: "arrow.down")
                card(.sent, icon: "arrow.up")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 24) {
                sinceStart.frame(width: 210)
                byApp
            }
        }
        .padding(24)
        .whileVisible { await model.watch() }
    }

    private func card(_ direction: NetworkModel.Direction, icon: String) -> some View {
        let values = model.history.map { $0[direction] }
        // Below this, the line would make mountains out of nothing.
        let most = max(values.max() ?? 0, 10_000)
        return VStack(alignment: .leading, spacing: 8) {
            Label(direction.rawValue, systemImage: icon).font(.system(size: 13, weight: .semibold))
            if let rate = model.rate {
                MonitorNumber(NetworkText.speed(rate[direction]))
            } else {
                Text(model.hasReadTotal ? "Não disponível" : "Lendo…")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
            }
            Sparkline(values: values.map { $0 / most }, limit: NetworkModel.historyLimit, color: Theme.sky)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var sinceStart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Desde que o Mac ligou").font(.system(size: 15, weight: .bold))
            fact("Recebidos", model.total.map { DisplayText.size(Int64(clamping: $0.received)) })
            fact("Enviados", model.total.map { DisplayText.size(Int64(clamping: $0.sent)) })
            fact("Pacotes", model.total.map { NetworkText.count($0.packets) })
        }
    }

    private func fact(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                Spacer()
                Text(value ?? (model.hasReadTotal ? "Não disponível" : "…"))
                    .font(.system(size: 15, weight: .bold)).monospacedDigit()
            }
            Theme.cardStroke.frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var byApp: some View {
        let apps = model.top(20, by: model.direction)
        let most = apps.first?.rate?[model.direction] ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Por app").font(.system(size: 15, weight: .bold))
                Spacer()
                Picker("Mostrar", selection: Bindable(model).direction) {
                    ForEach(NetworkModel.Direction.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("App").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Agora").frame(width: 90, alignment: .trailing)
                    Text("Até agora").frame(width: 80, alignment: .trailing)
                }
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
                    Text(NetworkText.empty(model)).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
            }
            .card(padding: 14)
            Text(NetworkText.scope).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ app: NetworkModel.AppFlow, most: Double) -> some View {
        let name = DisplayText.printable(app.name)
        let rate = app.rate?[model.direction]
        let speed = NetworkText.speed(of: app, model.direction, in: model)
        let total = DisplayText.size(Int64(app.total[model.direction]))
        return HStack(spacing: 12) {
            HStack(spacing: 10) {
                AppIcon(path: app.appPath, side: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    MonitorBar(share: most > 0 ? (rate ?? 0) / most : 0, color: Theme.sky, height: 3)
                        .frame(maxWidth: 240)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(speed.shown).fontWeight(.semibold).frame(width: 90, alignment: .trailing)
                .accessibilityLabel("Agora, \(speed.spoken)")
            Text(total).frame(width: 80, alignment: .trailing)
                .accessibilityLabel("Até agora, \(total)")
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.vertical, 6)
    }
}

@MainActor enum NetworkText {
    static func empty(_ model: NetworkModel) -> String {
        if !model.hasReadApps { return "Medindo por \(model.seconds) segundos…" }
        return model.isMissingApps ? "Não disponível" : "Nenhum app usou a rede ainda."
    }

    /// Never a zero in place of what is not known.
    static func speed(
        of app: NetworkModel.AppFlow, _ direction: NetworkModel.Direction, in model: NetworkModel
    ) -> (shown: String, spoken: String) {
        if let rate = app.rate { return (speed(rate[direction]), speed(rate[direction])) }
        return model.isMissingApps ? ("—", "não disponível") : ("…", "medindo")
    }

    static let privacy = "Só conta quanto passa. Com quem cada app conversa não é lido nem mostrado."
    static let scope =
        "Agora: média dos últimos 5 segundos. Até agora: o que passou com a Rede à vista, aqui ou no painel da barra de menus. "
        + "O tráfego que não sai do Mac não conta."

    static func speed(_ bytes: Double) -> String {
        DisplayText.size(Int64(max(bytes, 0).rounded())) + "/s"
    }

    static func count(_ number: UInt64) -> String {
        let millions = Double(number) / 1_000_000
        if millions >= 1 {
            let text = String(format: "%.1f", millions).replacingOccurrences(of: ".", with: ",")
            return "\(text) \(millions < 1.95 ? "milhão" : "milhões")"
        }
        return number >= 1000 ? "\(number / 1000) mil" : "\(number)"
    }
}
