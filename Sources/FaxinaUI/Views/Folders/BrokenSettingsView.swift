import SwiftUI

/// The configuration file cannot be read: say why and offer nothing to edit.
struct BrokenSettingsView: View {
    let model: SettingsModel

    var body: some View {
        EmptyState(
            art: .nothing,
            title: "Não foi possível ler os ajustes",
            detail: model.errorMessage ?? "Confira o arquivo de configuração e tente de novo."
        ) {
            Button("Tentar de novo") { model.load() }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
        }
        .textSelection(.enabled)
    }
}
