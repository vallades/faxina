import FaxinaCore
import SwiftUI

enum MonitorText {
    static func pressure(_ pressure: MemoryUse.Pressure?) -> String {
        switch pressure {
        case .normal: "Normal"
        case .high: "Alta"
        case .critical: "Crítica"
        case nil: "Não disponível"
        }
    }

    static func color(_ pressure: MemoryUse.Pressure?) -> Color {
        switch pressure {
        case .high: Theme.amber
        case .critical: Theme.coral
        case .normal, nil: Theme.aqua
        }
    }

    /// Something that spends a little does not spend nothing.
    static func share(_ share: Double) -> String {
        share > 0 && share < 0.01 ? "< 1%" : DisplayText.percent(share)
    }

    static func scope(energy: Bool) -> String {
        "CPU: 100% é um núcleo inteiro. "
            + (energy ? "Energia: parte do que estes processos gastam agora, e não o índice do Monitor de Atividade. " : "")
            + "Os processos de outros usuários, e os que o macOS roda fora da sua conta, entram só nos totais."
    }

    static func change(from earlier: (date: Date, free: Int64), to free: Int64) -> String {
        let difference = free - earlier.free
        let since = "desde \(DisplayText.day(earlier.date).prefix(5))"
        // Less than this comes and goes by itself.
        guard abs(difference) >= 1_000_000_000 else { return "Quase igual \(since)" }
        return "\(DisplayText.size(abs(difference))) \(difference > 0 ? "a mais" : "a menos") \(since)"
    }

    static func question(_ name: String) -> String { "Encerrar \(name)?" }
    static func consequence(_ request: MonitorModel.Request) -> String {
        (request.targets.count > 1 ? "Há \(request.targets.count) cópias abertas, e todas recebem o pedido. " : "") + consequence
    }

    private static let consequence =
        "O app recebe um pedido para fechar, como Command-Q. Se houver algo para salvar, ele pode perguntar antes. "
        + "A Faxina não força."
}

struct MonitorNumber: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 30, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
    }
}

struct MonitorBar: View {
    let share: Double
    let color: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { area in
            Capsule().fill(Color.white.opacity(0.16))
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: area.size.width * min(max(share, 0), 1))
                }
        }
        .frame(height: height)
    }
}

/// A line from 0 to 100%, with the newest value on the right.
struct Sparkline: View {
    let values: [Double]
    let limit: Int
    var color = Theme.aqua

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let step = size.width / CGFloat(limit - 1)
            let start = size.width - step * CGFloat(values.count - 1)
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: start + step * CGFloat(index), y: 1 + (size.height - 2) * (1 - min(max(value, 0), 1)))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: start, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(color.opacity(0.18)))
            context.stroke(line, with: .color(color), lineWidth: 1.5)
        }
        .accessibilityHidden(true)
    }
}

/// Nothing at all for what Faxina does not close.
struct QuitButton: View {
    let model: MonitorModel
    let app: AppUse
    let title: String
    let ask: (MonitorModel.Request) -> Void

    var body: some View {
        if model.closing.contains(app.id) {
            ProgressView().controlSize(.small).accessibilityLabel("Esperando \(model.name(app)) fechar")
        } else if model.canQuit(app) {
            Button(title) { if let request = model.request(app) { ask(request) } }
                .accessibilityLabel("Encerrar \(model.name(app))")
        }
    }
}

extension View {
    func quitQuestion(_ request: Binding<MonitorModel.Request?>, model: MonitorModel) -> some View {
        alert(
            MonitorText.question(request.wrappedValue?.name ?? ""),
            isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } }),
            presenting: request.wrappedValue
        ) { request in
            Button("Encerrar", role: .destructive) { Task { await model.quit(request) } }
            Button("Cancelar", role: .cancel) {}
        } message: { request in
            Text(MonitorText.consequence(request))
        }
    }
}
