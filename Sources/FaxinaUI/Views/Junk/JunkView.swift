import AppKit
import FaxinaCore
import SwiftUI

/// "Lixo e caches": one screen per phase of `JunkModel`.
struct JunkView: View {
    let state: AppState

    private var model: JunkModel { state.junk }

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
                JunkConfirmationView(model: model, review: review)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            start
        case .scanning:
            CleanupProgressView(title: "Procurando…", progress: model.progress) { model.cancel() }
        case .checking:
            CleanupProgressView(title: "Conferindo o que você escolheu…", progress: "") { model.cancel() }
        case .results, .confirming:
            if let found = model.found { JunkResultsView(model: model, found: found) }
        case .cleaning:
            VStack(spacing: 0) {
                CleanupProgressView(title: "Limpando…", progress: model.progress, cancel: nil)
                Button(model.isStopping ? "Parando…" : "Parar") { model.stop() }
                    .buttonStyle(CapsuleButtonStyle())
                    .disabled(model.isStopping)
            }
        case .done(let review, let results, let stoppedEarly):
            JunkDoneView(state: state, review: review, results: results, stoppedEarly: stoppedEarly)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Lixo e caches",
                subtitle: "Encontra caches de apps e navegadores, logs e instaladores antigos. "
                    + "Verificar só lê: nada é removido sem a sua confirmação.")
            Spacer(minLength: 0)
            Image(systemName: "eraser")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Theme.lime)
                .accessibilityHidden(true)
            Text("Os caches do macOS e dos apps da Apple ficam de fora, e senhas, histórico e favoritos dos navegadores também.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
            if model.needsAccess { FullDiskAccessButton() }
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") { Task { await model.scan() } }
        }
        .padding(24)
    }

    private var confirming: Binding<Bool> {
        let model = state.junk
        return Binding(
            get: { if case .confirming = model.phase { true } else { false } },
            set: { shown in
                if !shown, case .confirming = model.phase { model.cancel() }
            })
    }
}

enum JunkText {
    static func items(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) itens" }

    static func name(_ group: LogGroup) -> String {
        switch group.name {
        case nil: "Logs soltos"
        case "DiagnosticReports"?: "Relatórios de falhas"
        case let name?: DisplayText.printable(name)
        }
    }

    static func detail(_ installer: Installer) -> String {
        let age = FileText.age(installer.file)
        guard let app = installer.installedApp else { return age }
        return "Parece ser do \(DisplayText.printable(app)), que está instalado · " + age
    }

    /// `nil` when nothing is open.
    static func open(_ items: [CacheItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let size = CleanupText.upTo(items.reduce(Int64(0)) { $0 + $1.size })
        return items.count == 1
            ? "Um app aberto segura \(size). Feche-o para limpar o cache dele."
            : "Há apps abertos segurando \(size). Feche cada um para limpar o cache dele."
    }

    /// Says which, when more than one app writes there: all of them have to close.
    static func open(_ item: CacheItem, _ apps: [String]) -> String {
        item.bundleIDs.count > 1 && !apps.isEmpty
            ? "Aberto agora: " + DisplayText.printable(apps.joined(separator: ", ")) : "Aberto agora"
    }

    static func detail(_ item: CacheItem) -> String {
        guard item.action == .delete else { return "Vai para a Lixeira" }
        return item.kind == .browser ? "Páginas e imagens guardadas" : "O app cria de novo"
    }

    static func unknown(_ count: Int) -> String {
        (count == 1 ? "1 outra pasta de cache fica como está" : "\(count) outras pastas de cache ficam como estão")
            + ": não dá para saber com certeza de qual app instalado."
    }
}

private struct JunkResultsView: View {
    let model: JunkModel
    let found: JunkScanResult
    private var caches: CacheScanResult { found.caches }

    private static let groups: [(kind: CacheItem.Kind, title: String, detail: String)] = [
        (.browser, "Caches de navegadores", "Senhas, histórico e favoritos ficam."),
        (.app, "Caches de outros apps", "A Faxina não sabe o que há dentro. Vão para a Lixeira, e dá para devolver."),
    ]

    var body: some View {
        Group {
            if found.isEmpty { nothing } else { list }
        }
        .whileVisible {
            while !Task.isCancelled {
                await model.refreshOpen()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var nothing: some View {
        EmptyState(
            art: .nothing, title: "Nada para limpar",
            detail: "Nenhum cache de app instalado com mais de 1 MB, nem logs ou instaladores com mais de 30 dias."
                + (caches.unknown > 0 ? " " + JunkText.unknown(caches.unknown) : "")
        ) {
            HStack(spacing: 10) {
                CleanupSkippedButton(skipped: found.skipped)
                rescan
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(
                title: "Lixo e caches",
                subtitle: "Só vem marcado o que o navegador cria de novo sozinho.")
            if model.needsAccess { FullDiskAccessButton() }
            if let text = JunkText.open(caches.items.filter { model.open.contains($0.path) }) {
                Label {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.groups, id: \.title) { group in
                        let items = caches.items.filter { $0.kind == group.kind }
                        if !items.isEmpty {
                            JunkGroupCard(model: model, title: group.title, detail: group.detail, items: items)
                        }
                    }
                    if !found.logs.isEmpty {
                        JunkFilesCard(
                            model: model, title: "Logs e relatórios antigos",
                            detail: "Sem mudanças há mais de 30 dias. Vão para a Lixeira.",
                            rows: found.logs.map {
                                .init(
                                    id: $0.id, name: JunkText.name($0), detail: FileText.files($0.files.count),
                                    icon: "doc.text", size: $0.size)
                            })
                    }
                    if !found.installers.isEmpty {
                        JunkFilesCard(
                            model: model, title: "Instaladores antigos",
                            detail: "Em Downloads há mais de 30 dias. Vão para a Lixeira. Confira: um .dmg também pode guardar arquivos seus.",
                            rows: found.installers.map {
                                .init(
                                    id: $0.id, name: DisplayText.printable(($0.file.path as NSString).lastPathComponent),
                                    detail: JunkText.detail($0), icon: "shippingbox", size: $0.file.size)
                            })
                    }
                    if caches.unknown > 0 {
                        Text(JunkText.unknown(caches.unknown))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            footer
        }
        .padding(24)
    }

    private var footer: some View {
        let count = model.selectedCount
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 0 ? "Nada escolhido" : CleanupText.upTo(model.selectedSize))
                    .font(.system(size: 20, weight: .bold))
                Text("Na escolha: \(JunkText.items(count)). Você confirma antes de remover.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CleanupSkippedButton(skipped: found.skipped)
            rescan
            Button("Conferir limpeza") { Task { await model.review() } }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .disabled(count == 0)
        }
        .card(padding: 14)
    }

    private var rescan: some View {
        Button("Verificar de novo") { Task { await model.scan() } }.buttonStyle(CapsuleButtonStyle())
    }
}

private struct JunkGroupCard: View {
    let model: JunkModel
    let title: String
    let detail: String
    let items: [CacheItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 8)
            ForEach(items) { item in
                Divider().overlay(Theme.cardStroke)
                row(item)
            }
        }
        .card(padding: 16)
    }

    private var header: some View {
        let choosable = items.filter(model.canChoose)
        return HStack(alignment: .top) {
            // With no source at all, it would look checked.
            Toggle(sources: choosable.isEmpty ? [.constant(false)] : choosable.map(selection), isOn: \.self) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(choosable.isEmpty)
            Spacer()
            Text(CleanupText.upTo(items.reduce(Int64(0)) { $0 + $1.size })).font(.system(size: 14, weight: .semibold))
        }
    }

    private func selection(_ item: CacheItem) -> Binding<Bool> {
        let model = model
        return Binding(get: { model.isSelected(item) }, set: { model.set([item], selected: $0) })
    }

    private func row(_ item: CacheItem) -> some View {
        let name = DisplayText.printable(item.name)
        let open = model.open.contains(item.path)
        let waiting = model.waiting.contains(item.path)
        return HStack(spacing: 10) {
            Toggle("Escolher o cache de \(name)", isOn: selection(item))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!model.canChoose(item))
            AppIcon(path: item.appPath, side: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(open ? JunkText.open(item, model.openApps(item)) : JunkText.detail(item))
                    .font(.system(size: 11))
                    .foregroundStyle(open ? Theme.amber : Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if waiting {
                ProgressView().controlSize(.small).accessibilityLabel(open ? "Esperando fechar" : "Medindo de novo")
            } else if open {
                Button("Encerrar") { Task { await model.quit(item) } }
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityLabel("Encerrar \(name)")
            }
            Text(CleanupText.upTo(item.size)).font(.system(size: 13, weight: .semibold)).fixedSize()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(DisplayText.path(item.path))
        .contextMenu {
            Button("Mostrar no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
        }
    }
}

/// Folders of logs, or installers. Nothing here ever comes chosen.
private struct JunkFilesCard: View {
    struct Row: Identifiable {
        var id: String
        var name: String
        var detail: String
        var icon: String
        var size: Int64
    }

    let model: JunkModel
    let title: String
    let detail: String
    let rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Toggle(sources: rows.map(selection), isOn: \.self) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                Spacer()
                Text(CleanupText.upTo(rows.reduce(Int64(0)) { $0 + $1.size })).font(.system(size: 14, weight: .semibold))
            }
            .padding(.bottom, 8)
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Divider().overlay(Theme.cardStroke)
                    line(row)
                }
            }
        }
        .card(padding: 16)
    }

    private func selection(_ row: Row) -> Binding<Bool> {
        let model = model
        return Binding(get: { model.isSelected(row.id) }, set: { model.set(row.id, selected: $0) })
    }

    private func line(_ row: Row) -> some View {
        HStack(spacing: 10) {
            Toggle("Escolher \(row.name)", isOn: selection(row)).toggleStyle(.checkbox).labelsHidden()
            Image(systemName: row.icon)
                .font(.system(size: 18))
                .foregroundStyle(Theme.lime)
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(row.detail).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(CleanupText.upTo(row.size)).font(.system(size: 13, weight: .semibold)).fixedSize()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(DisplayText.path(row.id))
        .contextMenu {
            Button("Mostrar no Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
            }
        }
    }
}

/// The icon of an installed app, or a plain symbol.
struct AppIcon: View {
    let path: String?
    let side: CGFloat

    /// The monitor draws the same icons every two seconds.
    private static let icons = NSCache<NSString, NSImage>()

    private static func icon(_ path: String) -> NSImage {
        if let icon = icons.object(forKey: path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(icon, forKey: path as NSString)
        return icon
    }

    var body: some View {
        Group {
            if let path {
                Image(nsImage: Self.icon(path)).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(Theme.secondaryText).padding(3)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
