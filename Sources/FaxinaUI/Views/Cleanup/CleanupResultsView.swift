import FaxinaCore
import SwiftUI

/// What the scan found, to choose from.
struct CleanupResultsView: View {
    let model: CleanupModel
    let plan: Plan

    var body: some View {
        if plan.candidates.isEmpty {
            nothing
        } else {
            VStack(spacing: 14) {
                header
                list
                footer
            }
            .padding(24)
        }
    }

    private var nothing: some View {
        EmptyState(
            art: .nothing, title: "Nada para limpar",
            detail: "Nenhuma pasta de projeto parado passou em todas as verificações."
        ) {
            HStack(spacing: 10) {
                CleanupSkippedButton(skipped: plan.skipped)
                CleanupRescanButton(model: model)
            }
        }
    }

    private var header: some View {
        let total = plan.candidates.reduce(Int64(0)) { $0 + $1.realSize }
        return ScreenHeader(
            title: "Projetos parados",
            subtitle: "Encontrado: \(CleanupText.folders(plan.candidates.count)), \(CleanupText.upTo(total)).")
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(CleanupGroup.allCases) { group in
                    let rows = candidates(in: group)
                    if !rows.isEmpty {
                        CleanupGroupCard(model: model, group: group, candidates: rows)
                    }
                }
            }
        }
    }

    private func candidates(in group: CleanupGroup) -> [Candidate] {
        plan.candidates
            .filter { CleanupGroup(ruleID: $0.ruleID) == group }
            .sorted { $0.realSize != $1.realSize ? $0.realSize > $1.realSize : $0.path < $1.path }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            chosen.frame(maxWidth: .infinity, alignment: .leading)
            RoundButton(title: "Limpar") {
                Task { await model.review() }
            }
            .disabled(model.selectedCandidates.isEmpty)
            VStack(alignment: .trailing, spacing: 8) {
                CleanupRescanButton(model: model)
                CleanupSkippedButton(skipped: plan.skipped)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var chosen: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(CleanupText.upTo(model.selectedSize)).font(.system(size: 22, weight: .bold))
            Text("Escolhido: \(CleanupText.folders(model.selectedCandidates.count))")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            Text("Você confirma antes de remover.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

struct CleanupRescanButton: View {
    let model: CleanupModel

    var body: some View {
        Button("Verificar de novo") {
            Task { await model.scan() }
        }
        .buttonStyle(CapsuleButtonStyle())
    }
}
