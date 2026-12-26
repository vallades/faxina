import FaxinaCore
import SwiftUI

/// A plan from an assistant, or what became of it. Only numbers: nothing it wrote is shown.
struct SuggestionCard: View {
    let model: CleanupModel
    /// There is a folder to search.
    let canReview: Bool

    var body: some View {
        // A newer plan is told even after following another.
        if let suggestion = model.suggestion, suggestion.id != model.followed?.id {
            card(
                title: "Plano sugerido por um assistente",
                detail: "\(CleanupText.folders(suggestion.count)), \(CleanupText.upTo(suggestion.size)). Rever procura de novo."
            ) {
                Button("Dispensar") { model.dismissSuggestion() }.buttonStyle(CapsuleButtonStyle())
                    .accessibilityLabel("Dispensar o plano sugerido")
                Button("Rever") { Task { await model.followSuggestion() } }.buttonStyle(CapsuleButtonStyle())
                    .disabled(!canReview)
                    .accessibilityLabel("Rever o plano sugerido")
            }
        } else if let followed = model.followed {
            card(title: Self.title(followed), detail: Self.detail(followed)) { EmptyView() }
        }
    }

    static func title(_ followed: CleanupModel.Followed) -> String {
        switch followed.marked {
        case 0: "Nada do plano do assistente vale mais"
        case 1: "O plano do assistente marcou 1 pasta"
        default: "O plano do assistente marcou \(followed.marked) pastas"
        }
    }

    static func detail(_ followed: CleanupModel.Followed) -> String {
        let gone = switch followed.gone {
        case 0: ""
        case 1: "1 pasta do plano mudou ou não foi encontrada, e ficou de fora."
        default: "\(followed.gone) pastas do plano mudaram ou não foram encontradas, e ficaram de fora."
        }
        let check = followed.marked == 0 ? "" : "Confira a lista: dá para mudar o que está marcado."
        return [gone, check].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func card(title: String, detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles").foregroundStyle(Theme.lavender).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                SettingNote(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons()
        }
        .card(padding: 14)
    }
}
