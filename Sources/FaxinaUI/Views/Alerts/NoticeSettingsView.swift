import AppKit
import FaxinaCore
import SwiftUI

/// Notifications of macOS, off until someone asks for them.
struct NoticeSettingsView: View {
    let model: NoticesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Avisos do macOS").font(.system(size: 13, weight: .semibold))
                    Text(
                        "Mostra uma notificação quando o disco está quase cheio ou a memória fica sob pressão, "
                            + "no máximo uma por dia de cada, e quando a verificação agendada acha o que limpar. "
                            + "O texto não cita apps, arquivos nem pastas.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Avisos do macOS", isOn: Binding(get: { model.settings.isOn }, set: { isOn in
                    Task { await model.setOn(isOn) }
                }))
                .toggleStyle(.switch).labelsHidden()
                .disabled(model.isAsking || model.status == .unavailable && !model.settings.isOn)
            }
            switch model.status {
            case .denied:
                problem(
                    "O macOS está bloqueando os avisos da Faxina. Libere em Ajustes do Sistema, em Notificações.",
                    "Abrir Ajustes do Sistema"
                ) { Self.openPane() }
            case .notAsked where model.settings.isOn && !model.isAsking:
                problem(
                    "O macOS precisa da sua permissão de novo. Isso acontece quando a Faxina é compilada outra vez.",
                    "Permitir"
                ) { Task { await model.ask() } }
            case .unavailable:
                Text("Só funciona com a Faxina aberta como aplicativo, montado por scripts/build-app.sh.")
                    .font(.system(size: 12))
            default: EmptyView()
            }
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
            }
            if model.settings.isOn { quiet }
        }
        .card(padding: 18)
        .whileVisible {
            // Whoever goes to the system settings comes back with another answer.
            while !Task.isCancelled {
                await model.readStatus()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func problem(_ text: String, _ title: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(title, action: action).buttonStyle(CapsuleButtonStyle())
        }
    }

    private var quiet: some View {
        let hours = Bindable(model).quiet
        return HStack(spacing: 8) {
            Text("Silêncio").font(.system(size: 13)).accessibilityHidden(true)
            Spacer(minLength: 0)
            Button("Mostrar um exemplo") { Task { await model.test() } }
                .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.lavender)
                .padding(.trailing, 8)
                .disabled(model.status != .allowed)
            Group {
                hour("Início do silêncio", hours.from)
                Text("às").font(.system(size: 13))
                hour("Fim do silêncio", hours.to)
            }
            .disabled(!model.quiet.isOn)
            Toggle("Silêncio", isOn: hours.isOn).toggleStyle(.switch).labelsHidden()
        }
    }

    private func hour(_ title: String, _ minutes: Binding<Int>) -> some View {
        Picker(title, selection: minutes) {
            ForEach(0..<24, id: \.self) { Text("\($0)h").tag($0 * 60) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private static func openPane() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}
