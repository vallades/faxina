import FaxinaCore
import SwiftUI

/// "Verificação inteligente": the searches one by one, then what they found.
struct SmartScanView: View {
    let state: AppState

    private var model: SmartScanModel { state.smart }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            Group {
                switch model.phase {
                case .idle: start
                case .scanning(let step): scanning(step)
                case .results(let date): SmartResultsView(state: state, date: date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .whileVisible {
            // It may finish with this screen already open, and with nobody in front of it.
            while !Task.isCancelled {
                state.schedule.markSeenIfInUse()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(title: "Verificação inteligente", subtitle: SmartText.introduction)
            Spacer(minLength: 0)
            Art(name: .broom, side: 140)
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") { Task { await model.scan() } }
                .disabled(state.isActing)
        }
        .padding(24)
    }

    private func scanning(_ current: SmartScanModel.Step) -> some View {
        let steps = model.steps
        let position = steps.firstIndex(of: current) ?? 0
        return VStack(spacing: 16) {
            Art(name: .broom, side: 120)
            Text("Verificando…").font(.system(size: 22, weight: .bold))
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(steps.enumerated()), id: \.element) { index, step in
                    HStack(spacing: 12) {
                        Group {
                            if index == position {
                                ProgressView().controlSize(.small)
                            } else {
                                let warns = index < position && SmartText.needsAttention(model.status(of: step))
                                Image(
                                    systemName: warns
                                        ? "exclamationmark.circle" : index < position ? "checkmark.circle.fill" : "circle"
                                )
                                .foregroundStyle(
                                    warns ? Theme.amber : index < position ? Theme.lavender : Theme.secondaryText)
                            }
                        }
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                        Text(step.title)
                            .font(.system(size: 14, weight: index == position ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if index < position {
                            Text(SmartText.value(model.status(of: step)))
                                .font(.system(size: 13))
                                .monospacedDigit()
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(step.title)
                    .accessibilityValue(
                        index == position
                            ? "Procurando" : index < position ? SmartText.value(model.status(of: step)) : "Na fila")
                }
            }
            .frame(width: 400)
            .card()
            Text(model.progress)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 520, minHeight: 16)
            Button("Cancelar") { model.cancel() }
                .buttonStyle(CapsuleButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(24)
    }
}

private struct SmartResultsView: View {
    let state: AppState
    let date: Date

    private var model: SmartScanModel { state.smart }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    cards([.projects, .junk], prominent: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Para rever").font(.system(size: 15, weight: .bold))
                        Text("Ficam fora da conta: só você sabe o que pode sair.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.top, 6)
                    cards([.largeFiles, .duplicates, .trash], prominent: false)
                }
            }
            footer
        }
        .padding(24)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(SmartText.headline(total: model.total, model.coverage))
                    .font(.system(size: 16, weight: .semibold))
                if model.total > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("até").font(.system(size: 28, weight: .bold))
                        Text(DisplayText.size(model.total)).font(.system(size: 52, weight: .bold)).monospacedDigit()
                    }
                }
                Text(SmartText.when(date, isScheduled: model.isScheduled) + SmartText.gap(total: model.total, model.coverage, old: model.hasOldTotal))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            CleanupSkippedButton(skipped: model.skipped)
            Button("Verificar de novo") { Task { await model.scan() } }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(state.isActing)
        }
    }

    private func cards(_ steps: [SmartScanModel.Step], prominent: Bool) -> some View {
        // The wide cards only need a third line for the longest text.
        let lines = prominent && !steps.contains(where: model.isFromBefore) ? 2 : 3
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: steps.count), spacing: 12) {
            ForEach(steps, id: \.self) { step in
                let status = model.status(of: step)
                let detail = SmartText.detail(step, status, old: model.isFromBefore(step))
                Button {
                    state.section = step.section
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: step.icon)
                                .font(.system(size: 22, weight: .light))
                                .foregroundStyle(step.tint)
                            Spacer()
                            Image(systemName: "arrow.right").foregroundStyle(step.tint)
                        }
                        .frame(height: 30)
                        .accessibilityHidden(true)
                        Text(step.title).font(.system(size: 13, weight: .semibold))
                        Text(SmartText.value(status))
                            .font(.system(size: prominent ? 28 : 20, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(SmartText.needsAttention(status) ? Theme.amber : Theme.secondaryText)
                            .lineLimit(lines, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                            .help(detail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The button only leads to the question of "Lixo e caches".
    @ViewBuilder private var footer: some View {
        if case .found(_, let count, _) = model.status(of: .junk), count > 0 {
            let chosen = state.junk.selectedCount
            HStack(spacing: 16) {
                Text(SmartText.offer(count: chosen, size: state.junk.selectedSize))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if chosen > 0 {
                    RoundButton(title: "Limpar") { Task { await state.reviewJunk() } }
                        .disabled(state.isActing)
                } else {
                    Button("Escolher") { state.section = .junk }
                        .buttonStyle(CapsuleButtonStyle(prominent: true))
                }
            }
        }
    }
}

extension SmartScanModel.Step {
    var title: String {
        switch self {
        case .projects: "Projetos parados"
        case .junk: "Lixo e caches"
        case .largeFiles: "Arquivos grandes"
        case .duplicates: "Duplicados"
        case .trash: "Lixeiras"
        }
    }

    var section: Screen {
        switch self {
        case .projects: .projects
        case .junk: .junk
        case .largeFiles: .largeFiles
        case .duplicates: .duplicates
        case .trash: .trash
        }
    }

    var icon: String {
        switch self {
        case .projects: "hammer"
        case .junk: "eraser"
        case .largeFiles: "doc.on.doc"
        case .duplicates: "square.on.square"
        case .trash: "trash"
        }
    }

    var tint: Color {
        switch self {
        case .projects, .trash: Theme.lavender
        case .junk: Theme.lime
        case .largeFiles: Theme.amber
        case .duplicates: Color(red: 1.0, green: 0.60, blue: 0.82)
        }
    }
}

@MainActor enum SmartText {
    typealias Status = SmartScanModel.Status

    static let introduction =
        "Procura projetos parados, lixo e caches, arquivos grandes, duplicados e mede as Lixeiras, de uma vez. "
        + "Só lê: nada é removido."

    static func summary(_ model: SmartScanModel) -> String {
        switch model.phase {
        case .idle: introduction
        case .scanning(let step): "Verificando agora: \(step.title)."
        case .results(let date):
            headline(total: model.total, model.coverage)
                + (model.total > 0 ? " " + CleanupText.upTo(model.total) : "") + ". "
                + when(date, isScheduled: model.isScheduled)
                + (model.hasOldTotal ? oldTotal : "")
        }
    }

    private static let oldTotal = " Parte é de uma busca anterior, que ficou como estava."

    static func headline(total: Int64, _ coverage: SmartScanModel.Coverage) -> String {
        if total > 0 { return "Dá para recuperar" }
        return switch coverage {
        case .complete: "Nada para limpar em projetos, lixo e caches"
        case .afterCleaning: "Verifique de novo para medir o que sobrou"
        case .searching: "Uma busca ainda está em andamento"
        case .partial: "Não deu para medir tudo"
        }
    }

    /// The headline already says so when there is no total.
    static func gap(total: Int64, _ coverage: SmartScanModel.Coverage, old: Bool = false) -> String {
        let before = old ? oldTotal : ""
        guard total > 0 else { return before }
        let rest =
            switch coverage {
            case .complete: ""
            case .afterCleaning: " O que sobrou da limpeza não entra nesta conta."
            case .searching: " Uma busca ainda está em andamento e pode aumentar esta conta."
            case .partial: " Projetos ou lixo ficaram, em parte, fora desta conta."
            }
        return before + rest
    }

    static func when(_ date: Date, isScheduled: Bool = false, now: Date = Date()) -> String {
        let how = isScheduled ? "Verificado pela agenda" : "Verificado"
        return Calendar.current.isDate(date, inSameDayAs: now)
            ? "\(how) hoje às " + String(DisplayText.dateTime(date).suffix(5)) + "."
            : "\(how) em " + DisplayText.dateTime(date) + "."
    }

    static func value(_ status: Status) -> String {
        switch status {
        case .found(_, 0, let incomplete): incomplete ? "Não deu para ver tudo" : "Nada"
        case .found(let size, _, _): CleanupText.upTo(size)
        case .searching: "Procurando…"
        case .cleaned(let whole): whole ? "Limpeza concluída" : "Com pendências"
        case .outdated: "Mudou depois"
        case .noFolder: "Sem pasta escolhida"
        case .failed: "Não deu para verificar"
        case .inUse: "Em uso"
        case .leftOut: "Fora da agenda"
        case .notChecked: "Não verificado"
        }
    }

    static func detail(_ step: SmartScanModel.Step, _ status: Status, old: Bool) -> String {
        detail(step, status) + (old ? " É de uma busca anterior: abra para refazer." : "")
    }

    static func detail(_ step: SmartScanModel.Step, _ status: Status) -> String {
        switch status {
        // "Nenhum" would be more than what is known.
        case .found(_, 0, true): "Parte não pôde ser lida, então pode haver algo."
        case .found(_, let count, let incomplete):
            found(step, count) + "." + (incomplete ? " Parte não pôde ser lida, então pode haver mais." : "")
        case .searching: "O resultado aparece aqui quando terminar."
        case .cleaned(true): "Verifique de novo para ver o que sobrou."
        case .cleaned(false): "Nem tudo saiu. Abra para ver o que ficou."
        case .outdated: "Algo foi removido depois da medição. Verifique de novo."
        case .noFolder: "Abra para escolher onde procurar."
        case .failed(let reason): reason
        case .inUse: "Há cópias de um arquivo só, com algo marcado. Abra para terminar."
        case .leftOut: "A verificação agendada não compara arquivos. Abra para procurar."
        case .notChecked: "Verifique de novo, ou abra para procurar só aqui."
        }
    }

    static func needsAttention(_ status: Status) -> Bool {
        switch status {
        case .found(_, _, let incomplete): incomplete
        case .noFolder, .failed, .cleaned(false): true
        case .searching, .cleaned(true), .outdated, .inUse, .leftOut, .notChecked: false
        }
    }

    private static func found(_ step: SmartScanModel.Step, _ count: Int) -> String {
        switch step {
        case .projects:
            count == 0 ? "Nenhuma pasta de projeto parado" : CleanupText.folders(count) + " de dependências e builds"
        case .junk:
            count == 0 ? "Nenhum cache, log ou instalador antigo" : JunkText.items(count) + ": caches, logs e instaladores"
        case .largeFiles:
            (count == 0 ? "Nenhum arquivo" : FileText.files(count))
                + " de \(LargeFilesModel.MinimumSize.fifty.rawValue / 1_000_000) MB ou mais"
        case .duplicates:
            count == 0 ? "Nenhum arquivo repetido" : count == 1 ? "1 grupo de cópias" : "\(count) grupos de cópias"
        case .trash:
            count == 0 ? "Vazias" : JunkText.items(count) + ". Quem esvazia é o Finder"
        }
    }

    static func offer(count: Int, size: Int64) -> String {
        count == 0
            ? "Em Lixo e caches, nada vem marcado agora. Abra para escolher."
            : "Limpa só o que está marcado em Lixo e caches: \(JunkText.items(count)), \(CleanupText.upTo(size)). "
                + "Você confere tudo antes."
    }
}
