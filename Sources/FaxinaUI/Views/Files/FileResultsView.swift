import AppKit
import FaxinaCore
import QuickLook
import SwiftUI

/// The files found, with filters. Nothing comes chosen.
struct FileResultsView: View {
    @Bindable var model: LargeFilesModel
    @State private var preview: URL?

    var body: some View {
        let files = model.visibleFiles()
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(
                title: "Arquivos grandes",
                subtitle: "\(FileText.files(files.count)), \(FileText.total(files)). São seus, então nada vem marcado.")
            kinds
            filters
            notes
            if files.isEmpty {
                EmptyState(
                    art: .nothing, title: "Nada com estes filtros",
                    detail: "Mude os filtros ou escolha outras pastas nos Ajustes."
                ) {}
            } else {
                list(files)
            }
            bar
        }
        .padding(24)
        .quickLookPreview($preview)
    }

    private var kinds: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                chip("Todos", nil)
                ForEach(FileKind.allCases, id: \.self) { chip($0.title, $0) }
            }
            .padding(3)
            .background(Color.black.opacity(0.22), in: Capsule())
        }
    }

    private func chip(_ title: String, _ kind: FileKind?) -> some View {
        let selected = model.kind == kind
        return Button { model.kind = kind } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(selected ? Color.white.opacity(0.2) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Picker("Tamanho", selection: $model.minimumSize) {
                Text("Mais de 50 MB").tag(LargeFilesModel.MinimumSize.fifty)
                Text("Mais de 100 MB").tag(LargeFilesModel.MinimumSize.hundred)
                Text("Mais de 500 MB").tag(LargeFilesModel.MinimumSize.fiveHundred)
                Text("Mais de 1 GB").tag(LargeFilesModel.MinimumSize.thousand)
            }
            Picker("Data", selection: $model.age) {
                Text("Qualquer data").tag(LargeFilesModel.Age.any)
                Text("Há mais de 1 mês").tag(LargeFilesModel.Age.month)
                Text("Há mais de 6 meses").tag(LargeFilesModel.Age.halfYear)
                Text("Há mais de 1 ano").tag(LargeFilesModel.Age.year)
            }
            Spacer(minLength: 0)
            Button("Verificar de novo") {
                Task { await model.scan() }
            }
            .buttonStyle(CapsuleButtonStyle())
        }
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var notes: some View {
        if let result = model.result {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(FileText.files(result.filesRead)) lidos.")
                ForEach(result.refusedRoots, id: \.path) { root in
                    Text("Não verificada: \(DisplayText.path(root.path)) (\(DisplayText.printable(root.reason))).")
                        .foregroundStyle(Theme.amber)
                }
                if !result.unreadable.isEmpty {
                    Text("Pastas que o macOS não deixou ler: \(result.unreadable.count).")
                        .foregroundStyle(Theme.amber)
                        .help(result.unreadable.prefix(20).map(DisplayText.path).joined(separator: "\n"))
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
        }
    }

    private func list(_ files: [FoundFile]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(files) { file in
                    FileRow(model: model, file: file) { preview = URL(fileURLWithPath: file.path) }
                    Divider().overlay(Theme.cardStroke)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .card(padding: 12)
    }

    private var bar: some View {
        let chosen = model.selectedFiles
        let shown = Set(model.visibleFiles().map(\.path))
        let hidden = chosen.filter { !shown.contains($0.path) }.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chosen.isEmpty ? "Nada selecionado" : FileText.total(chosen))
                    .font(.system(size: 16, weight: .bold))
                Text(
                    chosen.isEmpty
                        ? "Marque o que quiser revisar"
                        : FileText.files(chosen.count) + (hidden > 0 ? ", \(hidden) fora do filtro atual" : "")
                )
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button("Desmarcar") { model.clearSelection() }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(chosen.isEmpty)
            Button("Mover para a Lixeira") {
                Task { await model.review() }
            }
            .buttonStyle(CapsuleButtonStyle(prominent: true))
            .disabled(chosen.isEmpty)
        }
        .card(padding: 14)
    }
}

private struct FileRow: View {
    let model: LargeFilesModel
    let file: FoundFile
    let look: () -> Void

    var body: some View {
        let name = DisplayText.printable((file.path as NSString).lastPathComponent)
        let folder = DisplayText.path((file.path as NSString).deletingLastPathComponent)
        HStack(spacing: 10) {
            Toggle(
                name,
                isOn: Binding(
                    get: { model.selection.contains(file.path) }, set: { model.set(file, selected: $0) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(systemName: file.kind.icon)
                .foregroundStyle(Theme.ink)
                .frame(width: 30, height: 30)
                .background(file.kind.tint, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text("\(file.kind.title), \(folder)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .help(DisplayText.path(file.path))
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(FileText.age(file)).foregroundStyle(Theme.secondaryText)
                if file.sharesSpace {
                    Text("divide espaço com outra cópia").foregroundStyle(Theme.amber)
                }
            }
            .font(.system(size: 11))
            Text("até \(DisplayText.size(file.size))")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .frame(width: 100, alignment: .trailing)
            icon("eye", "Ver \(name)", look)
            icon("folder", "Mostrar \(name) no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
