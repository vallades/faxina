import AppKit
import FaxinaCore
import QuickLook
import SwiftUI

struct DuplicatesView: View {
    let state: AppState

    private var model: DuplicatesModel { state.duplicates }

    var body: some View {
        FileFlowView(
            state: state, model: model, tone: Screen.duplicates.tone, searching: "Procurando cópias…"
        ) {
            FileStartView(
                settings: state.settings, title: "Duplicados",
                subtitle: "Encontra arquivos com o mesmo conteúdo, a partir de 1 MB. "
                    + "Você escolhe qual cópia fica, e nada vem marcado.",
                icon: "square.on.square", tint: Color(red: 0.96, green: 0.61, blue: 0.83),
                scan: { await model.scan() }
            ) {
                CheckOneFileButton(model: model)
                    .disabled(state.settings.settings?.fileRoots.isEmpty ?? true)
            }
        } results: {
            DuplicateResultsView(model: model)
        }
    }
}

/// Asks for a file and looks for its copies.
private struct CheckOneFileButton: View {
    let model: DuplicatesModel

    var body: some View {
        Button("Verificar um arquivo…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.message = "Escolha um arquivo para procurar cópias dele nas suas pastas de arquivos."
            panel.prompt = "Verificar"
            guard panel.runModal() == .OK, let file = panel.url else { return }
            Task { await model.scan(for: file) }
        }
        .buttonStyle(CapsuleButtonStyle())
    }
}

private struct DuplicateResultsView: View {
    let model: DuplicatesModel
    @State private var preview: URL?

    private var groups: [DuplicateGroup] { model.result?.groups ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Duplicados", subtitle: subtitle)
            HStack(alignment: .top, spacing: 10) {
                if let result = model.result {
                    ScanNotes(
                        summary: "Arquivos lidos: \(result.filesRead)."
                            + (result.skipped > 0
                                ? " Ficaram de fora, por não dar para comparar: \(result.skipped)." : ""),
                        refusedRoots: result.refusedRoots, unreadable: result.unreadable)
                }
                Spacer(minLength: 0)
                CheckOneFileButton(model: model)
                Button("Procurar tudo") { Task { await model.scan() } }.buttonStyle(CapsuleButtonStyle())
            }
            if groups.isEmpty {
                EmptyState(
                    art: model.hasMoved ? .clean : .nothing,
                    title: model.hasMoved ? "Nenhuma cópia restante" : "Nenhuma cópia encontrada",
                    detail: "Só foram procuradas as pastas de arquivos escolhidas nos Ajustes."
                ) {}
            } else {
                list
                bar
            }
        }
        .padding(24)
        .quickLookPreview($preview)
    }

    private var subtitle: String {
        if let file = model.checkedFile { return "Cópias de \(DisplayText.path(file))" }
        let freed = groups.reduce(0) { $0 + model.freed($1) }
        let count = groups.count == 1 ? "1 grupo" : "\(groups.count) grupos"
        if groups.allSatisfy(\.isAlreadyShared) {
            return "\(count) de cópias que já dividem o espaço. Removê-las não libera nada."
        }
        return "\(count), até \(DisplayText.size(freed)) em cópias. Escolha qual fica em cada um."
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(FileKind.allCases, id: \.self) { kind in
                    let groups = groups.filter { $0.files[0].kind == kind }
                    if !groups.isEmpty {
                        HStack(spacing: 8) {
                            KindIcon(kind: kind, side: 20)
                            Text(kind.plural).font(.system(size: 13, weight: .bold))
                        }
                        .padding(.top, 4)
                        ForEach(groups) { group in
                            GroupCard(model: model, group: group) { preview = URL(fileURLWithPath: $0.path) }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var bar: some View {
        let chosen = model.selectedGroups
        let freed = chosen.reduce(0) { $0 + model.freed($1) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chosen.isEmpty ? "Nada selecionado" : "até " + DisplayText.size(freed))
                    .font(.system(size: 16, weight: .bold))
                Text(
                    chosen.isEmpty
                        ? "Marque os grupos que quiser revisar"
                        : (chosen.count == 1 ? "1 grupo selecionado" : "\(chosen.count) grupos selecionados")
                )
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button("Desmarcar") { model.clearSelection() }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(chosen.isEmpty)
            Button("Mover cópias") { Task { await model.review() } }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .disabled(chosen.isEmpty)
        }
        .card(padding: 14)
    }
}

private struct GroupCard: View {
    let model: DuplicatesModel
    let group: DuplicateGroup
    let look: (FoundFile) -> Void
    @State private var showsAll = false

    private static let shown = 12

    var body: some View {
        let keeper = model.keeper(of: group)
        let first = group.files[0]
        let name = DisplayText.printable((first.path as NSString).lastPathComponent)
        let selected = model.selection.contains(group.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if !group.isAlreadyShared {
                    Toggle(
                        "Mover as outras cópias de \(name)",
                        isOn: Binding(get: { selected }, set: { model.set(group, selected: $0) })
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text("\(group.files.count) cópias de \(DisplayText.size(first.size))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if group.isAlreadyShared {
                    Text("Já dividem o espaço").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                } else {
                    Text("até \(DisplayText.size(model.freed(group)))")
                        .font(.system(size: 14, weight: .bold))
                        .monospacedDigit()
                }
            }
            // The one that stays is always in sight.
            let visible = showsAll ? group.files : Array(group.files.prefix(Self.shown))
            LazyVStack(spacing: 8) {
                ForEach(visible) { file in row(file, keeper: keeper, selected: selected) }
                if !visible.contains(where: { $0.path == keeper.path }) {
                    row(keeper, keeper: keeper, selected: selected)
                }
            }
            if visible.count < group.files.count {
                Button("Mostrar as \(group.files.count) cópias") { showsAll = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.leading, group.isAlreadyShared ? 0 : 26)
            }
        }
        .card(padding: 14)
    }

    private func row(_ file: FoundFile, keeper: FoundFile, selected: Bool) -> some View {
        let fate = DuplicatesModel.fate(of: file, keeper: keeper)
        let path = DisplayText.path(file.path)
        // Clones of the one that stays, or of something else, maybe out of this list.
        let note: String? = group.isAlreadyShared || fate == .staysToo
            ? "Clone, não libera espaço" : (fate == .goes && file.sharesSpace ? "Divide espaço com outro arquivo" : nil)
        return HStack(spacing: 8) {
            Button { model.keep(file, in: group) } label: {
                HStack(spacing: 8) {
                    if !group.isAlreadyShared {
                        Image(systemName: fate == .stays ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(fate == .stays ? Color(red: 1.0, green: 0.72, blue: 0.88) : Theme.text)
                    }
                    Text(path)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(group.isAlreadyShared || group.firstMustStay)
            .help(path)
            .accessibilityLabel("Manter \(path)")
            .accessibilityAddTraits(fate == .stays ? .isSelected : [])
            if let note {
                Text(note)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
            Text(group.firstMustStay && fate == .stays ? "Fica (fora das pastas)" : label(fate, selected: selected))
                .font(.system(size: 11, weight: fate == .goes && selected ? .semibold : .regular))
                .foregroundStyle(fate == .goes && selected ? Theme.amber : Theme.secondaryText)
                .frame(width: group.firstMustStay ? 130 : 104, alignment: .trailing)
            RowButton(symbol: "eye", label: "Ver \(path)") { look(file) }
            RowButton(symbol: "folder", label: "Mostrar \(path) no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
            }
        }
        .padding(.leading, group.isAlreadyShared ? 0 : 26)
    }

    /// Only a chosen group has copies that go.
    private func label(_ fate: DuplicatesModel.Fate, selected: Bool) -> String {
        if group.isAlreadyShared { return "" }
        return switch fate {
        case .stays: "Fica"
        case .staysToo: "Fica também"
        case .goes: selected ? "Vai para a Lixeira" : "Cópia"
        }
    }
}
