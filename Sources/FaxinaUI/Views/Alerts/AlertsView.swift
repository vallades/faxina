import FaxinaCore
import SwiftUI

/// What needs attention, each with the way to the screen where something can be done.
struct AlertsView: View {
    let state: AppState

    private var model: AlertsModel { state.alerts }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ScreenHeader(title: "Alertas", subtitle: "A Faxina avisa e sugere. Quem decide é você.")
                    if state.waitingCount == 0 { nothing }
                    section("Precisam de você", model.visible.filter(\.isUrgent))
                    section("Quando der", model.visible.filter { !$0.isUrgent }, scan: state.finishedScan, needsScan: state.schedule.needsScan)
                }
                .padding(24)
            }
            Theme.cardStroke.frame(height: 1)
            footer
        }
        .whileVisible {
            // Someone came to see: what was solved in the meantime goes away now.
            await state.disk.readSpace()
            await state.checkAlerts()
            model.refreshTrash()
        }
    }

    private var nothing: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            Text("Nada precisa de você agora").font(.system(size: 20, weight: .bold))
            Text("Quando algo aparecer, fica aqui e no painel da barra de menus até passar ou você dispensar.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    @ViewBuilder private func section(_ title: String, _ kinds: [AlertKind], scan: Date? = nil, needsScan: Bool = false) -> some View {
        if !kinds.isEmpty || scan != nil || needsScan {
            Text(title).font(.system(size: 15, weight: .bold)).padding(.top, 6)
            ForEach(kinds, id: \.self) { kind in
                card(
                    kind.icon, isUrgent: kind.isUrgent, title: AlertText.title(kind),
                    detail: AlertText.detail(kind, model.readings, days: state.battery.days),
                    since: model.book.alerts[kind]?.since, action: AlertText.action(kind), screen: kind.screen
                ) { model.dismiss(kind) }
            }
            if let scan {
                card(
                    "calendar", isUrgent: false, title: "A verificação agendada terminou",
                    detail: SmartText.summary(state.smart) + " Nada foi apagado: só você decide.",
                    since: scan, action: "Ver resultado", screen: .smartScan
                ) { state.schedule.markSeen() }
            }
            if needsScan {
                card(
                    "calendar.badge.exclamationmark", isUrgent: false, title: "A verificação agendada espera por você",
                    detail: ScheduleText.need, since: nil, action: "Verificar", screen: .smartScan
                ) { state.schedule.hideNeed() }
            }
        }
    }

    private func card(
        _ icon: String, isUrgent: Bool, title: String, detail: String, since: Date?, action: String, screen: Screen,
        dismiss: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: isUrgent ? 30 : 20))
                .foregroundStyle(isUrgent ? Theme.coral : Theme.amber)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: isUrgent ? 18 : 14, weight: .bold))
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let since {
                    Text(AlertText.since(since)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Dispensar", action: dismiss)
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityLabel("Dispensar: \(title)")
                Button(action) { state.section = screen }
                    .buttonStyle(CapsuleButtonStyle(prominent: isUrgent))
            }
            .fixedSize()
        }
        .card(padding: isUrgent ? 20 : 16)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(AlertText.footnote(model))
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Escolher alertas") { state.openSettings(.alerts) }.buttonStyle(CapsuleButtonStyle())
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}

extension AlertKind {
    /// Where something can be done about it.
    var screen: Screen {
        switch self {
        case .disk: .smartScan
        case .memory: .live
        case .battery: .battery
        case .trash: .trash
        }
    }

    var icon: String {
        switch self {
        case .disk: "internaldrive"
        case .memory: "memorychip"
        case .battery: "battery.25percent"
        case .trash: "trash"
        }
    }
}

enum AlertText {
    static func title(_ kind: AlertKind) -> String {
        switch kind {
        case .disk: "O disco está quase cheio"
        case .memory: "A memória está sob pressão"
        case .battery: "A bateria perdeu capacidade"
        case .trash: "A Lixeira está grande"
        }
    }

    static func action(_ kind: AlertKind) -> String {
        switch kind {
        case .disk: "Ver o que limpar"
        case .memory: "Ver quem usa mais"
        case .battery: "Ver a bateria"
        case .trash: "Abrir Lixeiras"
        }
    }

    static func detail(_ kind: AlertKind, _ readings: AlertReadings, days: [MonitorDay]) -> String {
        switch kind {
        case .disk:
            let left = readings.space.map { "Restam \(DisplayText.size($0.free)) de \(DisplayText.size($0.total)). " } ?? ""
            return left + "Sem espaço, o macOS fica lento e os apps podem não conseguir salvar."
        case .memory:
            return "Os apps abertos pedem mais memória do que o Mac tem, e ele pode ficar lento. "
                + "Veja quem usa mais e decida se encerra algum."
        case .battery:
            guard let capacity = readings.capacity else { return "Ela segura menos do que quando era nova." }
            let earlier = days.first { ($0.capacity ?? 0) > capacity }
            let before = earlier.flatMap { day in day.capacity.map { " Em \(DisplayText.day(day.date)) eram \($0)%." } }
            return "Segura \(capacity)% do que segurava quando era nova.\(before ?? "")"
        case .trash:
            let size = readings.trash.map {
                $0.isPartial
                    ? "Ocupa \(DisplayText.size($0.size)) ou mais: parte não pôde ser lida. "
                    : "Ocupa até \(DisplayText.size($0.size)). "
            } ?? ""
            return size + "Esvaziar é com você, no Finder."
        }
    }

    static func since(_ date: Date, now: Date = Date()) -> String {
        let text = DisplayText.dateTime(date)
        return Calendar.current.isDate(date, inSameDayAs: now) ? "Desde hoje às \(text.suffix(5))" : "Desde \(text)"
    }

    @MainActor static func footnote(_ model: AlertsModel) -> String {
        "A Faxina só confere enquanto está aberta, nem que seja só na barra de menus."
            // An alert from before it could no longer be read stays, and would contradict this.
            + (model.limits.trash && !model.visible.contains(.trash) ? trash(model.trashProblem).map { " " + $0 } ?? "" : "")
    }

    /// Why there is no alert about the Trash.
    static func trash(_ problem: TrashSummary.Content?) -> String? {
        switch problem {
        case .denied: "A Lixeira fica sem alerta: o macOS só deixa medi-la com o Acesso Total ao Disco."
        case .protected: "A Lixeira fica sem alerta, porque está protegida ou guarda algo protegido."
        case .unreadable: "A Lixeira fica sem alerta: não foi possível medi-la."
        case .read, nil: nil
        }
    }
}

/// Which alerts are on, and from what point.
struct AlertSettings: View {
    let model: AlertsModel

    private static let free: [Int64] = [10, 20, 50, 100, 200]
    private static let trash: [Int64] = [1, 5, 10, 20, 50]

    var body: some View {
        let limits = Bindable(model).limits
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Alertas").font(.system(size: 13, weight: .semibold))
                Text("Aparecem na tela Alertas e no painel da barra. Cada um aparece uma vez, até passar ou você dispensar.")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            row("Disco quase cheio", limits.disk) {
                Picker("Espaço livre", selection: limits.diskFree) {
                    Text("Abaixo de 10%, até 50 GB").tag(Int64?.none)
                    ForEach(Self.free, id: \.self) { Text("Abaixo de \($0) GB").tag(Int64?.some($0 * 1_000_000_000)) }
                }
                .disabled(!model.limits.disk)
            }
            row("Memória sob pressão por 5 minutos", limits.memory) {}
            row("Bateria abaixo de 80% da capacidade original", limits.battery) {}
            row("Lixeira grande", limits.trash) {
                Picker("Tamanho da Lixeira", selection: limits.trashSize) {
                    ForEach(Self.trash, id: \.self) { Text("Acima de \($0) GB").tag($0 * 1_000_000_000) }
                }
                .disabled(!model.limits.trash)
            }
            if model.limits.trash, let problem = AlertText.trash(model.trashProblem) {
                Text(problem).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18)
    }

    private func row(_ title: String, _ isOn: Binding<Bool>, @ViewBuilder limit: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            limit().labelsHidden().fixedSize()
            Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
        .frame(minHeight: 24)
    }
}
