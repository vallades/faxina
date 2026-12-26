import AppKit
import FaxinaCore
import SwiftUI

/// "Arquivar": one screen per phase of `ArchiveModel`.
struct ArchiveView: View {
    let state: AppState

    private var model: ArchiveModel { state.archive }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
                if model.needsSettings {
                    Button("Abrir as pastas protegidas") { state.openSettings(.folders) }
                        .buttonStyle(CapsuleButtonStyle())
                        .padding(.top, 10)
                }
                if model.unfinished != nil {
                    Button("Continuar essa cópia") { Task { await model.resumeUnfinished() } }
                        .buttonStyle(CapsuleButtonStyle(prominent: true))
                        .padding(.top, 10)
                }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: asking) {
            switch model.phase {
            case .confirming(let review): ArchiveCopyQuestion(model: model, review: review)
            case .confirmingRemoval(let copy): ArchiveRemovalQuestion(model: model, copy: copy)
            default: EmptyView()
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .choosing, .confirming:
            ArchiveChoiceView(model: model)
        case .checking:
            CleanupProgressView(title: "Conferindo o original e o HD…", progress: "") { model.cancel() }
        case .copying:
            ArchiveProgressView(
                model: model, title: "Copiando para o HD…", stop: "Parar",
                note: "Pode levar um bom tempo: cada arquivo é gravado e depois lido de volta. O original não é tocado.")
        case .copied(let copy), .confirmingRemoval(let copy):
            ArchiveCopiedView(model: model, copy: copy)
        case .removing:
            ArchiveProgressView(
                model: model, title: "Conferindo tudo de novo…", stop: "Deixar o original",
                note: "O original só vai para a Lixeira se tudo continuar igual.")
        case .removed(let copy, let removal):
            ArchiveRemovedView(state: state, copy: copy, isInDoubt: removal.doubt != nil)
        case .stopped(let review, let reason, let leftover):
            ArchiveStoppedView(model: model, review: review, reason: reason, leftover: leftover)
        case .list:
            ArchiveListView(model: model)
        case .verifying(let record):
            ArchiveProgressView(
                model: model, title: "Conferindo “\(DisplayText.printable(record.name))”…", stop: "Parar",
                note: "Cada arquivo é lido do HD e comparado com o que foi copiado. Nada é alterado.")
        }
    }

    private var asking: Binding<Bool> {
        let model = model
        return Binding(
            get: {
                switch model.phase {
                case .confirming, .confirmingRemoval: true
                default: false
                }
            },
            set: { shown in if !shown { model.cancel() } })
    }
}

enum ArchiveText {
    static func content(_ review: ArchiveReview) -> String {
        let size = DisplayText.size(review.size)
        return review.isFolder ? "\(FileText.files(review.files)), \(size)" : size
    }

    /// Where on the disk, starting by its name.
    static func place(_ review: ArchiveReview, _ path: String? = nil) -> String {
        let path = path ?? review.destination
        let mount = review.volume.path
        guard path.hasPrefix(mount + "/") else { return DisplayText.path(path) }
        return DisplayText.printable(review.volume.name + path.dropFirst(mount.count))
    }

    /// What the disk will not hold, or that may not work from there.
    static func warnings(_ review: ArchiveReview) -> [(text: String, items: [String], count: Int)] {
        var all: [(text: String, items: [String], count: Int)] = []
        let format = review.volume.formatName
        if review.links > 0, !review.volume.keepsLinks {
            all.append(("Este disco (\(format)) não guarda links. A cópia fica sem eles, então a Faxina não oferece remover o original.", [], review.links))
        }
        if review.lossCount > 0 {
            all.append((
                "Este disco (\(format)) não guarda uma parte destes arquivos, comum nos antigos do Mac. "
                    + "A cópia fica incompleta, então a Faxina não oferece remover o original.",
                review.losses, review.lossCount))
        }
        if review.outsideLinkCount > 0 {
            all.append((
                "Estes links apontam para fora do que você escolheu. O que eles mostram não vai junto.",
                review.outsideLinks, review.outsideLinkCount))
        }
        return all
    }

    static func remaining(_ progress: ArchiveProgress) -> String {
        "\(DisplayText.size(progress.done)) de \(DisplayText.size(progress.total))"
    }
}

// MARK: - Choosing

private struct ArchiveChoiceView: View {
    @Bindable var model: ArchiveModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ScreenHeader(
                    title: "Arquivar",
                    subtitle: "Leva um arquivo ou uma pasta para um HD externo e confere a cópia, byte por byte. "
                        + "O original só sai do Mac depois, se você confirmar.")
                Spacer(minLength: 0)
                Button("Já arquivados") { model.showList() }.buttonStyle(CapsuleButtonStyle())
            }
            step(
                1, "O que arquivar", model.source.map { DisplayText.path($0.path) } ?? "Um arquivo ou uma pasta do Mac.",
                chosen: model.source != nil, button: model.source == nil ? "Escolher…" : "Trocar…"
            ) {
                if let url = choose(files: true, "Escolha o arquivo ou a pasta que vai para o HD.") { model.choose(source: url) }
            }
            step(
                2, "Onde guardar", model.folder.map { DisplayText.path($0.path) } ?? "Uma pasta do HD externo, ou o próprio HD.",
                chosen: model.folder != nil, button: model.folder == nil ? "Escolher…" : "Trocar…"
            ) {
                let start = URL(fileURLWithPath: "/Volumes", isDirectory: true)
                if let url = choose(files: false, "Escolha a pasta do HD externo que vai receber a cópia.", in: start) {
                    model.choose(folder: url)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("3. Nome no HD").font(.system(size: 15, weight: .semibold))
                TextField("Nome da cópia", text: $model.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(model.source == nil)
            }
            .card(padding: 18)
            // The smallest window has no room for both.
            if model.errorMessage == nil {
                Text("Nada é filtrado nem compactado: a cópia abre direto no Finder. A Faxina nunca substitui o que já está no HD.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                RoundButton(title: "Conferir") { Task { await model.review() } }.disabled(!model.canReview)
                Spacer()
            }
        }
        .padding(24)
    }

    private func step(
        _ number: Int, _ title: String, _ detail: String, chosen: Bool, button: String, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(title)").font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12, design: chosen ? .monospaced : .default))
                    .foregroundStyle(chosen ? Theme.text : Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: action)
                .buttonStyle(CapsuleButtonStyle(prominent: !chosen))
                .accessibilityLabel("\(button) \(title)")
        }
        .card(padding: 18)
    }

    private func choose(files: Bool, _ message: String, in start: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.canCreateDirectories = !files
        panel.allowsMultipleSelection = false
        // The link itself is what would be checked, and refused, not what it shows.
        panel.resolvesAliases = false
        panel.message = message
        panel.prompt = "Escolher"
        if let start { panel.directoryURL = start }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - Working

private struct ArchiveProgressView: View {
    let model: ArchiveModel
    let title: String
    let stop: String
    let note: String

    var body: some View {
        let progress = model.progress
        VStack(spacing: 16) {
            Art(name: .broom, side: 140)
            Text(progress?.phase == .verifying && model.isCopying ? "Lendo de volta e comparando…" : title)
                .font(.system(size: 22, weight: .bold))
            Group {
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(min(progress.done, progress.total)), total: Double(progress.total))
                } else {
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .tint(Theme.lavender)
            .frame(maxWidth: 420)
            Text(progress.map(ArchiveText.remaining) ?? " ").font(.system(size: 13, weight: .semibold)).monospacedDigit()
            Text(progress.map { DisplayText.printable($0.item) } ?? " ")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 520)
            Text(note)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button(model.isStopping ? "Parando…" : stop) { model.stop() }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(model.isStopping)
        }
        .padding(32)
    }
}

// MARK: - Results

private struct ArchiveCopiedView: View {
    let model: ArchiveModel
    let copy: ArchiveCopy

    var body: some View {
        let review = copy.review
        VStack(spacing: 14) {
            Art(name: .clean, side: 110)
            Text(copy.isIncomplete ? "Copiado, com faltas" : "Copiado e conferido").font(.system(size: 26, weight: .bold))
            Text("No HD: \(ArchiveText.content(review)). O original continua no lugar.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 10) {
                line("externaldrive.fill", ArchiveText.place(review), "A cópia")
                line("list.bullet.rectangle", ArchiveText.place(review, copy.manifestPath), "A lista do que foi copiado, para conferir no futuro")
                line("desktopcomputer", DisplayText.path(review.request.source), "O original")
                if copy.withoutAttributes > 0 {
                    Text(
                        "Itens que chegaram sem alguma etiqueta, comentário ou ícone do Finder: \(copy.withoutAttributes). "
                            + "O conteúdo deles está inteiro."
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if copy.isIncomplete, !review.isIncomplete {
                    Text("Algo que este disco não guarda surgiu durante a cópia. Ela está incompleta, então a Faxina não oferece remover o original.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(ArchiveText.warnings(review).enumerated()), id: \.offset) { _, warning in
                    Text("\(warning.text) (\(warning.count))")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 18)
            if !copy.isIncomplete {
                Text("Antes de remover o original, abra a cópia pelo HD e veja se tudo funciona.")
                    .font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Abrir no HD") { ArchiveFinder.show(review.destination) }.buttonStyle(CapsuleButtonStyle())
                Button("Deixar os dois") { model.startOver() }.buttonStyle(CapsuleButtonStyle())
                if !copy.isIncomplete {
                    Button("Remover o original…") { model.askRemoval() }.buttonStyle(CapsuleButtonStyle(prominent: true))
                }
            }
        }
        .padding(24)
    }

    private func line(_ icon: String, _ path: String, _ title: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.lavender).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondaryText).textSelection(.enabled)
            }
        }
    }
}

private struct ArchiveRemovedView: View {
    let state: AppState
    let copy: ArchiveCopy
    let isInDoubt: Bool

    var body: some View {
        VStack(spacing: 14) {
            Art(name: .clean, side: 130)
            Text(isInDoubt ? "Confira a Lixeira" : "Arquivado").font(.system(size: 26, weight: .bold))
            Text(
                isInDoubt
                    ? "O original não está mais no lugar. Antes de esvaziar a Lixeira, veja se o que está lá é o que você arquivou."
                    : "O original está na Lixeira. O espaço, \(CleanupText.upTo(copy.review.size)), só é liberado quando você a esvaziar.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            Text(ArchiveText.place(copy.review)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).card(padding: 14)
            Label(
                "Depois de esvaziar a Lixeira, a cópia do HD será a única. Se for importante, guarde outra em outro lugar.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.amber)
            HStack(spacing: 10) {
                Button("Abrir no HD") { ArchiveFinder.show(copy.review.destination) }
                Button("Ver histórico") { state.section = .history }
                Button("Arquivar outro") { state.archive.startOver() }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .padding(24)
    }
}

private struct ArchiveStoppedView: View {
    let model: ArchiveModel
    let review: ArchiveReview
    let reason: String?
    let leftover: String

    private var canResume: Bool { model.canResume(review, leftover) }

    private var advice: String {
        if leftover == review.destination {
            return model.isStoppedInList
                ? "Religue o HD e use “Continuar a cópia”, em Já arquivados: a Faxina confere se está tudo lá."
                : "Religue o HD e abra a cópia para ver se está tudo lá. Não remova o original antes disso."
        }
        guard canResume else {
            return "A Faxina não apaga nada do HD. Para copiar de novo com o mesmo nome, apague isso no Finder."
        }
        return (model.isStoppedInList
            ? "Dá para continuar de onde parou, agora ou depois, em Já arquivados."
            : "Dá para continuar de onde parou. Depois, basta escolher o mesmo item e a mesma pasta.")
            + " Se não quiser mais, apague essa pasta no Finder."
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 60, weight: .light))
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            Text(reason == nil ? "Você parou a cópia" : "A cópia não terminou").font(.system(size: 26, weight: .bold))
            if let reason {
                Text(reason).font(.system(size: 13)).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 560)
            }
            Text("O original não foi tocado.").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("O que foi gravado está no HD:").font(.system(size: 12, weight: .semibold))
                Text(ArchiveText.place(review, leftover))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
                Text(advice)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            .card(padding: 18)
            HStack(spacing: 10) {
                Button("Mostrar no HD") { ArchiveFinder.show(leftover) }.buttonStyle(CapsuleButtonStyle())
                Button("Voltar") { model.tryAgain() }.buttonStyle(CapsuleButtonStyle(prominent: !canResume))
                if canResume {
                    Button("Continuar a cópia") { Task { await model.resumeStopped() } }
                        .buttonStyle(CapsuleButtonStyle(prominent: true))
                }
            }
        }
        .padding(24)
    }
}

@MainActor enum ArchiveFinder {
    /// Only opens the Finder there: nothing is changed.
    static func show(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
