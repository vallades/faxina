import SwiftUI

struct SettingsView: View {
    let state: AppState

    var body: some View {
        // The file may have changed outside the app since it was read.
        content.onAppear { state.settings.load() }
    }

    @ViewBuilder private var content: some View {
        if let settings = state.settings.settings {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    FolderCards(model: state.settings)
                    FileRootsCard(model: state.settings)
                    idleDays(settings.idleDays)
                    firstRun
                    note
                }
                .frame(maxWidth: 680)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
        } else {
            BrokenSettingsView(model: state.settings)
        }
    }

    @ViewBuilder private var header: some View {
        ScreenHeader(title: "Ajustes", subtitle: "Onde procurar, o que proteger e quando um projeto está parado.")
        if let message = state.settings.errorMessage {
            ErrorBanner(message: message) { state.settings.errorMessage = nil }
        }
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

    private var firstRun: some View {
        HStack(spacing: 12) {
            Text("Primeira execução")
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            Button("Abrir de novo") { state.showingOnboarding = true }
                .buttonStyle(CapsuleButtonStyle())
                .accessibilityLabel("Abrir de novo a primeira execução")
        }
        .card(padding: 18)
    }

    private var note: some View {
        Text("O comando faxina usa estes mesmos ajustes, salvos em ~/.faxina/config.json.")
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
            .textSelection(.enabled)
    }
}
