import FaxinaCore
import SwiftUI

/// Before the first scan: what it does and where it will look.
struct CleanupStartView: View {
    let state: AppState

    private var roots: [String] { state.settings.settings?.roots ?? [] }

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Projetos parados",
                subtitle: "Encontra pastas de dependências e de build em projetos parados. "
                    + "Verificar só lê: nada é removido sem a sua confirmação.")
            Spacer(minLength: 0)
            // The smallest window also has to fit the card of a plan above this.
            Art(name: .broom, side: state.cleanup.suggestion == nil ? 140 : 80)
            folders
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") {
                Task { await state.cleanup.scan() }
            }
            .disabled(roots.isEmpty)
        }
        .padding(24)
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pastas para analisar").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(roots.isEmpty ? "Escolher nos Ajustes" : "Mudar nos Ajustes") {
                    state.openSettings(.folders)
                }
                .buttonStyle(CapsuleButtonStyle())
            }
            if roots.isEmpty {
                Text("Nenhuma pasta escolhida. Escolha ao menos uma para verificar.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                rootList
            }
        }
        .card()
        .frame(maxWidth: 520)
    }

    private var rootList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(roots, id: \.self) { root in
                    Label {
                        Text(DisplayText.path(root)).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "folder").foregroundStyle(Theme.lavender)
                    }
                    .font(.system(size: 12, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: min(CGFloat(roots.count) * 24, 120))
    }
}
