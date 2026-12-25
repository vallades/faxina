import AppKit
import SwiftUI

/// The first run: where to look and what to leave alone.
struct OnboardingView: View {
    let state: AppState

    var body: some View {
        if state.settings.settings == nil {
            BrokenSettingsView(model: state.settings)
        } else {
            VStack(spacing: 12) {
                content
                footer
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
        }
    }

    /// Centered while it fits, scrolls when it does not.
    private var content: some View {
        GeometryReader { space in
            ScrollView {
                HStack(spacing: 40) {
                    intro.frame(width: 340, alignment: .leading)
                    folders.frame(maxWidth: 480)
                }
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Art(name: .broom, side: 140)
            Text("Vamos arrumar a casa?")
                .font(.system(size: 34, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(
                "Escolha onde a Faxina pode procurar. Ela sugere, você confere, "
                    + "e nada sai do lugar sem a sua confirmação."
            )
            .font(.system(size: 14))
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            FullDiskAccessNote()
        }
    }

    private var folders: some View {
        VStack(spacing: 14) {
            if let message = state.settings.errorMessage {
                ErrorBanner(message: message) { state.settings.errorMessage = nil }
            }
            FolderCards(model: state.settings)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Text("Dá para mudar tudo isso depois, em Ajustes.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            RoundButton(title: "Começar") {
                state.showingOnboarding = false
                state.section = .home
            }
            .disabled(state.settings.settings?.roots.isEmpty ?? true)
        }
    }
}

/// Optional: the app works without it.
struct FullDiskAccessNote: View {
    var text = "Opcional: o Acesso Total ao Disco deixa a Faxina ler mais pastas. "
        + "Sem ele o app funciona, e o que ela não consegue ler fica como está."

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            FullDiskAccessButton()
        }
        .padding(.top, 4)
    }
}

struct FullDiskAccessButton: View {
    private static let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    var body: some View {
        Button("Abrir os Ajustes do Sistema") {
            if let url = URL(string: Self.pane) {
                NSWorkspace.shared.open(url)
            }
        }
        .buttonStyle(CapsuleButtonStyle())
    }
}
