import FaxinaCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "Geral"
    case alerts = "Alertas"
    case schedule = "Agenda"
    case folders = "Pastas"
    case assistants = "Assistentes"
    var id: Self { self }
}

struct SettingsView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Ajustes", subtitle: subtitle)
            Picker("Seção", selection: Bindable(state).settingsTab) {
                ForEach(SettingsTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            content
        }
        .frame(maxWidth: 680)
        .padding([.horizontal, .top], 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The file may have changed outside the app since it was read.
        .onAppear { state.settings.load() }
    }

    private var subtitle: String {
        switch state.settingsTab {
        case .general: "Como a Faxina abre e onde ela fica."
        case .alerts: "O que merece um alerta, e quando avisar."
        case .schedule: "Verificar de tempos em tempos, sem apagar nada."
        case .folders: "Onde procurar, o que proteger e quando um projeto está parado."
        case .assistants: "Deixar um assistente, como o Claude, montar planos. Só você limpa."
        }
    }

    @ViewBuilder private var content: some View {
        // The other sections do not depend on a file that could not be read.
        if state.settingsTab == .folders, state.settings.settings == nil {
            BrokenSettingsView(model: state.settings)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch state.settingsTab {
                    case .general: GeneralSettings(state: state)
                    case .alerts:
                        AlertSettings(model: state.alerts)
                        NoticeSettingsView(model: state.notices)
                    case .schedule: ScheduleSettings(state: state)
                    case .folders: folders
                    case .assistants: AssistantSettings(model: state.assistants)
                    }
                }
                .padding(.bottom, 32)
            }
        }
    }

    @ViewBuilder private var folders: some View {
        if let message = state.settings.errorMessage {
            ErrorBanner(message: message) { state.settings.errorMessage = nil }
        }
        FolderCards(model: state.settings)
        FileRootsCard(model: state.settings)
        idleDays(state.settings.settings?.idleDays ?? 0)
        SettingNote("O comando faxina usa estes mesmos ajustes, salvos em ~/.faxina/config.json.")
            .textSelection(.enabled)
    }

    private func idleDays(_ days: Int) -> some View {
        let binding = Binding(get: { days }, set: { state.settings.setIdleDays($0) })
        return HStack(spacing: 12) {
            Text("Dias sem atividade para um projeto contar como parado")
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            Text(days == 1 ? "1 dia" : "\(days) dias")
                .font(.system(size: 13))
                .monospacedDigit()
            Stepper("Dias sem atividade", value: binding, in: 0...Int.max)
                .labelsHidden()
        }
        .card(padding: 18)
    }
}

struct SettingNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A switch with what it does.
struct SettingSwitch: View {
    let title: String
    let detail: String
    let isOn: Binding<Bool>

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                SettingNote(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

private struct GeneralSettings: View {
    let state: AppState

    private var login: LoginItemModel { state.loginItem }

    var body: some View {
        SettingSwitch(
            title: "Ícone na barra de menus",
            detail: "Mostra o espaço livre e um painel. Com ele, fechar a janela não encerra a Faxina: "
                + "ela sai do Dock e fica só na barra. Para encerrar, use Sair da Faxina no painel. "
                + "Sem ele, alertas e agenda só funcionam com a janela aberta.",
            isOn: Bindable(state.menuBar).isOn
        )
        .card(padding: 18)
        openAtLogin
        HStack(spacing: 12) {
            Text("Primeira execução").font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            Button("Abrir de novo") { state.showingOnboarding = true }
                .buttonStyle(CapsuleButtonStyle())
                .accessibilityLabel("Abrir de novo a primeira execução")
        }
        .card(padding: 18)
    }

    private var openAtLogin: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingSwitch(
                title: "Abrir com o Mac",
                detail: state.menuBar.isOn
                    ? "A Faxina abre só na barra de menus, sem janela, para os alertas e a agenda funcionarem."
                    : login.status == .off
                        ? "Precisa do ícone na barra de menus."
                        : "Sem o ícone na barra de menus, a Faxina abre com a janela.",
                isOn: Binding(get: { login.status != .off }, set: { isOn in Task { await login.setOn(isOn) } })
            )
            .disabled(login.isChanging || (!state.menuBar.isOn && login.status == .off))
            if login.status == .blocked || login.hasFailed {
                HStack(spacing: 12) {
                    Text(
                        login.status == .blocked
                            ? "O macOS está impedindo. Libere a Faxina em Ajustes do Sistema, em Itens de Início."
                            : "O macOS não aceitou o pedido. Dá para adicionar ou tirar a Faxina à mão em Itens de Início.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Abrir Itens de Início") { login.openSettings() }.buttonStyle(CapsuleButtonStyle())
                }
            }
        }
        .card(padding: 18)
        .whileVisible {
            // Whoever goes to the system settings comes back with another answer.
            while !Task.isCancelled {
                await login.read()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

private struct ScheduleSettings: View {
    let state: AppState

    private var model: ScheduleModel { state.schedule }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingSwitch(
                title: "Verificação agendada",
                detail: "Faz a verificação inteligente na hora escolhida. Só lê: nada é apagado, e o que você marcou "
                    + "nas telas fica como está.",
                isOn: Binding(get: { model.schedule.isOn }, set: { model.setOn($0) })
            )
            .disabled(!model.canRun && !model.schedule.isOn)
            if !model.canRun {
                HStack(spacing: 12) {
                    Text(
                        model.schedule.isOn
                            ? ScheduleText.need
                            : "Antes, faça uma verificação inteligente até o fim, sem falhas. O macOS pode pedir "
                                + "permissão para algumas pastas, e é melhor responder com você por perto.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(state.smart.isScanning ? "Acompanhar" : "Verificar agora") {
                        state.section = .smartScan
                        Task { await state.smart.scan() }
                    }
                    .buttonStyle(CapsuleButtonStyle())
                    .disabled(state.isActing)
                }
            }
            if model.schedule.isOn { choices }
        }
        .card(padding: 18)
        SettingNote(
            "Funciona com a Faxina aberta, nem que seja só na barra de menus. Se o Mac estiver dormindo na hora, "
                + "a verificação é feita uma vez quando ele voltar. Duplicados e Lixeiras de outros discos "
                + "ficam de fora. O resultado fica na Verificação inteligente até você sair da Faxina.")
    }

    @ViewBuilder private var choices: some View {
        let schedule = model.schedule
        HStack(spacing: 8) {
            Text("Quando").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
            Picker("Dia", selection: Binding(
                get: { schedule.isDaily ? 0 : schedule.weekday },
                set: { day in
                    model.change {
                        $0.isDaily = day == 0
                        if day > 0 { $0.weekday = day }
                    }
                })
            ) {
                Text("Todo dia").tag(0)
                ForEach(Array(ScheduleText.days.enumerated()), id: \.offset) { Text($0.element).tag($0.offset + 1) }
            }
            Text("às").font(.system(size: 13))
            Picker("Hora", selection: Binding(get: { schedule.time }, set: { time in model.change { $0.time = time } })) {
                ForEach(0..<24, id: \.self) { Text("\($0)h").tag($0 * 60) }
            }
        }
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
        Toggle(isOn: Binding(get: { schedule.onlyPluggedIn }, set: { only in model.change { $0.onlyPluggedIn = only } })) {
            Text("Só com o Mac na tomada").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        if model.canRun, let next = schedule.next(after: Date()) { SettingNote("Próxima: \(ScheduleText.next(next)).") }
    }
}

enum ScheduleText {
    static let need =
        "As pastas escolhidas ou a cópia da Faxina mudaram, e o macOS pode pedir permissões de novo. "
        + "Faça uma verificação inteligente até o fim, sem falhas, para a agenda continuar."

    static let days = [
        "Domingo", "Segunda-feira", "Terça-feira", "Quarta-feira", "Quinta-feira", "Sexta-feira", "Sábado",
    ]

    static func next(_ date: Date, calendar: Calendar = .current) -> String {
        let day = days[(calendar.dateComponents([.weekday], from: date).weekday ?? 1) - 1].lowercased()
        let text = DisplayText.dateTime(date)
        return "\(day), \(text.prefix(5)), às \(text.suffix(5))"
    }
}
