import FaxinaCore
import SwiftUI

/// One screen per phase of a `FileMoveModel`. Each kind of search gives its own
/// start and results.
struct FileFlowView<Start: View, Results: View>: View {
    let state: AppState
    let model: FileMoveModel
    let tone: Tone
    let searching: String
    @ViewBuilder let start: Start
    @ViewBuilder let results: Results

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
                FileConfirmationView(model: model, review: review, tone: tone)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            start
        case .scanning:
            CleanupProgressView(title: searching, progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Conferindo o que você escolheu…", progress: model.progress) {
                model.cancel()
            }
        case .results, .confirming:
            results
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
            FileDoneView(
                state: state, model: model, review: review, results: results, stoppedEarly: stoppedEarly)
        }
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
