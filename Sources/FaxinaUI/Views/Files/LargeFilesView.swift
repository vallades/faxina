import FaxinaCore
import SwiftUI

/// Large files: one screen per phase of `LargeFilesModel`.
struct LargeFilesView: View {
    let state: AppState

    private var model: LargeFilesModel { state.files }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: confirming) {
            if case .confirming(let review) = model.phase {
                FileConfirmationView(model: model, review: review)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            start
        case .scanning:
            CleanupProgressView(title: "Procurando arquivos…", progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Conferindo o que você escolheu…", progress: model.progress) {
                model.cancel()
            }
        case .results, .confirming:
            FileResultsView(model: model)
        case .moving:
            VStack(spacing: 0) {
                CleanupProgressView(
                    title: "Movendo para a Lixeira…", progress: model.progress, cancel: nil)
                Button(model.isStopping ? "Parando…" : "Parar") { model.stop() }
                    .buttonStyle(CapsuleButtonStyle())
                    .disabled(model.isStopping)
                Text("O que já foi para a Lixeira continua lá.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 8)
            }
        case .done(let review, let results, let stoppedEarly):
            FileDoneView(state: state, review: review, results: results, stoppedEarly: stoppedEarly)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Arquivos grandes",
                subtitle: "Mostra o que ocupa mais espaço nas pastas que você escolher. "
                    + "São arquivos seus: nada vem marcado e nada é apagado de vez.")
            Spacer(minLength: 0)
            Image(systemName: "scalemass")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            ScrollView { FileRootsCard(model: state.settings) }
                .frame(maxWidth: 560, maxHeight: 220)
            if let message = state.settings.errorMessage {
                ErrorBanner(message: message) { state.settings.errorMessage = nil }.frame(maxWidth: 560)
            }
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") {
                Task { await model.scan() }
            }
            .disabled(state.settings.settings?.fileRoots.isEmpty ?? true)
        }
        .padding(24)
    }

    private var confirming: Binding<Bool> {
        let model = model
        return Binding(
            get: { if case .confirming = model.phase { true } else { false } },
            set: { shown in
                if !shown, case .confirming = model.phase { model.cancel() }
            })
    }
}
