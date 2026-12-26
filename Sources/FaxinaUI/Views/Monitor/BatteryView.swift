import AppKit
import FaxinaCore
import SwiftUI

/// How worn the battery is, its charge, and who spends the most energy.
struct BatteryView: View {
    let state: AppState
    @State private var request: MonitorModel.Request?

    private var model: BatteryModel { state.battery }
    private var monitor: MonitorModel { state.monitor }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach([model.errorMessage, monitor.errorMessage].compactMap { $0 }, id: \.self) { message in
                    ErrorBanner(message: message) {
                        if model.errorMessage == message { model.errorMessage = nil }
                        if monitor.errorMessage == message { monitor.errorMessage = nil }
                    }
                }
                if hasNoBattery {
                    ScreenHeader(title: "Bateria", subtitle: "O macOS não informou nenhuma bateria neste Mac.")
                } else {
                    HStack(alignment: .top, spacing: 24) {
                        summary
                        chart
                    }
                    facts
                }
                HStack(alignment: .top, spacing: 24) {
                    spenders
                    if !hasNoBattery { advice.frame(width: 320) }
                }
                Text(BatteryText.record).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }
            .padding(24)
        }
        .whileVisible { await model.watch() }
        .whileVisible { await monitor.watch() }
        .quitQuestion($request, model: monitor)
    }

    private var hasNoBattery: Bool { model.hasReadCharge && model.charge == nil }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Capacidade máxima").font(.system(size: 18, weight: .bold))
            if let capacity = model.health?.capacity {
                Text("\(capacity)%").font(.system(size: 72, weight: .bold)).monospacedDigit()
            } else {
                Text(model.hasReadHealth ? "Não disponível" : "Lendo…").font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
            Text(BatteryText.summary(model.health))
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var chart: some View {
        let points = model.days.compactMap { day in day.capacity.map { (day.date, $0) } }
        return VStack(alignment: .leading, spacing: 10) {
            if let first = points.first, let last = points.last, points.count > 1 {
                HStack {
                    Text("Capacidade").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(first.1 == last.1 ? "sem mudança" : "de \(first.1)% para \(last.1)%")
                        .foregroundStyle(Theme.secondaryText)
                }
                CapacityLine(points: points).frame(height: 84)
                HStack {
                    Text(DisplayText.day(first.0))
                    Spacer()
                    Text(DisplayText.day(last.0))
                }
                .foregroundStyle(Theme.secondaryText)
            } else {
                Text("Histórico").font(.system(size: 13, weight: .semibold))
                Text(BatteryText.history).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .frame(width: 288, alignment: .leading)
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var facts: some View {
        HStack(alignment: .top, spacing: 0) {
            fact("Condição", BatteryText.condition(model.health?.condition, hasRead: model.hasReadHealth))
            fact("Ciclos", model.health?.cycles.map(String.init) ?? (model.hasReadHealth ? "Não disponível" : "…"))
            fact("Carga agora", model.charge.map { "\($0.percent)%" } ?? "…")
            fact("Tempo", BatteryText.time(model.charge))
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Theme.cardStroke.frame(height: 1) }
        .overlay(alignment: .bottom) { Theme.cardStroke.frame(height: 1) }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            Text(value).font(.system(size: 15, weight: .bold)).monospacedDigit()
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private var spenders: some View {
        let apps = monitor.top(6, by: .energy).filter { ($0.energy ?? 0) > 0 }
        let most = apps.first?.energy ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            Text("Quem mais gasta energia agora").font(.system(size: 15, weight: .bold))
            if apps.isEmpty {
                // The first two readings take half a second.
                Text(!monitor.hasRead ? "Lendo…" : "Este Mac não informa a energia de cada app.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            }
            ForEach(apps) { app in
                HStack(spacing: 10) {
                    AppIcon(path: app.appPath, side: 26)
                    Text(monitor.name(app)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        .frame(width: 150, alignment: .leading)
                    MonitorBar(share: most > 0 ? (app.energy ?? 0) / most : 0, color: Theme.lime, height: 6)
                        .accessibilityHidden(true)
                    Text(app.energy.map(MonitorText.share) ?? "…").font(.system(size: 12, weight: .semibold))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            if !apps.isEmpty {
                Text(BatteryText.scope).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var advice: some View {
        let app = monitor.top(6, by: .energy).first { monitor.canQuit($0) && ($0.energy ?? 0) >= 0.2 }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Para durar mais").font(.system(size: 15, weight: .bold))
            if let app {
                HStack(spacing: 10) {
                    Text(verbatim: "Dos apps que dá para encerrar, \(monitor.name(app)) é o que mais gasta agora.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    QuitButton(model: monitor, app: app, title: "Encerrar") { request = $0 }
                        .buttonStyle(CapsuleButtonStyle())
                }
                Theme.cardStroke.frame(height: 1)
            }
            HStack(spacing: 10) {
                Text("O modo de pouca energia e o carregamento otimizado ficam nos Ajustes do Sistema.")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Abrir") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(CapsuleButtonStyle())
                .accessibilityLabel("Abrir os ajustes de Bateria")
            }
        }
        .font(.system(size: 13))
        .card(padding: 16)
    }
}

enum BatteryText {
    static let history =
        "O gráfico aparece a partir do segundo dia."
    static let record =
        "Uma vez por dia em que está aberta, a Faxina guarda a capacidade, os ciclos e o espaço livre, só neste Mac."
    static let scope =
        "Parte do que os seus apps e programas gastam agora. Os processos de outros usuários, e os que o macOS roda fora da sua conta, ficam de fora."

    static func summary(_ health: BatteryHealth?) -> String {
        let condition: String? =
            switch health?.condition {
            case .normal: "O macOS diz que a bateria está normal."
            case .service: "O macOS recomenda levar a bateria para manutenção."
            case nil: nil
            }
        let capacity = health?.capacity == nil ? nil : "O número é quanto ela segura hoje, em comparação com quando era nova."
        return [condition, capacity].compactMap { $0 }.joined(separator: " ")
    }

    static func condition(_ condition: BatteryHealth.Condition?, hasRead: Bool) -> String {
        switch condition {
        case .normal: "Normal"
        case .service: "Manutenção recomendada"
        case nil: hasRead ? "Não disponível" : "…"
        }
    }

    static func time(_ charge: BatteryCharge?) -> String {
        guard let charge else { return "…" }
        if let minutes = charge.minutesLeft {
            return charge.isCharging ? "\(duration(minutes)) até encher" : "Restam \(duration(minutes))"
        }
        if charge.isCharging { return "Carregando" }
        return charge.isPluggedIn ? "Na tomada" : "Calculando"
    }

    static func duration(_ minutes: Int) -> String {
        switch (minutes / 60, minutes % 60) {
        case (0, let rest): "\(rest) min"
        case (let hours, 0): "\(hours) h"
        case (let hours, let rest): "\(hours) h \(rest) min"
        }
    }
}

/// Days without a reading are only a longer stretch of the line.
private struct CapacityLine: View {
    let points: [(Date, Int)]

    var body: some View {
        Canvas { context, size in
            guard let first = points.first?.0, let last = points.last?.0, last > first else { return }
            // From a round number below the lowest: a drop of few points must be visible.
            let low = Double(max((points.map(\.1).min() ?? 0) - 5, 0) / 10 * 10)
            let span = last.timeIntervalSince(first)
            var line = Path()
            for (index, point) in points.enumerated() {
                let place = CGPoint(
                    x: size.width * point.0.timeIntervalSince(first) / span,
                    y: 1 + (size.height - 2) * (1 - (Double(point.1) - low) / (100 - low)))
                if index == 0 { line.move(to: place) } else { line.addLine(to: place) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(Theme.lime.opacity(0.18)))
            context.stroke(line, with: .color(Theme.lime), lineWidth: 1.5)
        }
        .accessibilityHidden(true)
    }
}
