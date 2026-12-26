import FaxinaCore
import SwiftUI

/// The cleaning flow: one screen per phase of `CleanupModel`.
struct CleanupView: View {
    let state: AppState

    private var model: CleanupModel { state.cleanup }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: DisplayText.printable(message)) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            switch model.phase {
            case .idle, .results: SuggestionCard(model: model, canReview: state.settings.settings?.roots.isEmpty == false)
                .padding([.horizontal, .top], 24)
            default: EmptyView()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .whileVisible {
            // An assistant may finish a plan while this screen is in sight.
            while !Task.isCancelled {
                await model.readSuggestion()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        // A real sheet: the whole window behind it, sidebar included, is out of
        // reach of the mouse and the keyboard.
        .sheet(item: confirmation) { pending in
            CleanupConfirmationView(model: model, review: pending.review)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            CleanupStartView(state: state)
        case .scanning:
            CleanupProgressView(title: "Procurando pastas…", progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Conferindo o que você escolheu…", progress: model.progress) {
                model.cancel()
            }
        case .results(let plan), .confirming(let plan, _):
            CleanupResultsView(model: model, plan: plan)
        case .cleaning:
            CleanupProgressView(title: "Limpando…", progress: model.progress, cancel: nil)
        case .done(_, let review, let results, let stoppedEarly):
            CleanupDoneView(state: state, review: review, results: results, stoppedEarly: stoppedEarly)
        }
    }

    private var confirmation: Binding<PendingConfirmation?> {
        let model = state.cleanup
        return Binding(
            get: {
                if case .confirming(let plan, let review) = model.phase {
                    PendingConfirmation(id: plan.id, review: review)
                } else {
                    nil
                }
            },
            set: { value in
                if value == nil, case .confirming = model.phase { model.cancel() }
            })
    }
}

private struct PendingConfirmation: Identifiable {
    let id: String
    let review: Review
}
