import FaxinaCore
import SwiftUI

/// Free space, what takes the rest, and the way to each search.
struct HomeView: View {
    let state: AppState

    private var model: DiskModel { state.disk }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let space = model.space { free(space) } else { ScreenHeader(title: "Início") }
                    usage
                    Text("Onde procurar").font(.system(size: 15, weight: .bold))
                    shortcuts
                }
                .padding(24)
            }
            Theme.cardStroke.frame(height: 1)
            smartScan
        }
        .task { await model.readSpace() }
    }

    /// Always in sight, whatever the height of the window.
    private var smartScan: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Verificação inteligente").font(.system(size: 15, weight: .semibold))
                Text(SmartText.summary(state.smart))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch state.smart.phase {
            case .idle:
                EmptyView()
            case .scanning:
                Button("Acompanhar") { state.section = .smartScan }.buttonStyle(CapsuleButtonStyle())
            case .results:
                Button("Ver resultado") { state.section = .smartScan }.buttonStyle(CapsuleButtonStyle())
            }
            RoundButton(title: "Verificar") {
                state.section = .smartScan
                Task { await state.smart.scan() }
            }
            .disabled(state.smart.isScanning || state.isActing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func free(_ space: DiskSpace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(HomeText.headline(space)).font(.system(size: 18, weight: .semibold))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(DisplayText.size(space.free)).font(.system(size: 58, weight: .bold)).monospacedDigit()
                Text("livres de \(DisplayText.size(space.total))")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var usage: some View {
        switch model.phase {
        case .idle:
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("O que ocupa o disco").font(.system(size: 15, weight: .semibold))
                    Text(DiskText.privacy)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Medir") { Task { await model.scan() } }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
            }
            .card(padding: 18)
        case .scanning:
            HStack(spacing: 16) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Medindo o disco…").font(.system(size: 15, weight: .semibold))
                    Text(model.progress)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minHeight: 16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancelar") { model.reset() }.buttonStyle(CapsuleButtonStyle())
            }
            .card(padding: 18)
        case .results(let usage, let space, let date):
            VStack(alignment: .leading, spacing: 14) {
                CategoryBar(shares: CategoryShare.all(usage, space: space), free: space?.free ?? 0)
                HStack(spacing: 12) {
                    Text(DiskText.when(date, outdated: model.isOutdated))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Medir de novo") { Task { await model.scan() } }.buttonStyle(CapsuleButtonStyle())
                    Button("Ver o mapa") { state.section = .diskMap }
                        .buttonStyle(CapsuleButtonStyle(prominent: true))
                }
                DiskNotes(usage: usage)
            }
            .card(padding: 18)
        }
    }

    private var shortcuts: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(HomeText.shortcuts(state), id: \.title) { shortcut in
                Button {
                    state.section = shortcut.section
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: shortcut.icon)
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(shortcut.tint)
                            .frame(height: 30)
                            .accessibilityHidden(true)
                        Text(shortcut.title).font(.system(size: 14, weight: .semibold))
                        Text(shortcut.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct CategoryShare: Identifiable, Equatable {
    var title: String
    var size: Int64
    var color: Color
    var id: String { title }

    /// Largest first, with what was not measured at the end.
    static func all(_ usage: DiskUsage, space: DiskSpace?) -> [CategoryShare] {
        var shares = DiskCategory.allCases
            .map { CategoryShare(title: $0.title, size: usage.categories[$0] ?? 0, color: $0.color) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        if let rest = space.map(usage.rest(of:)), rest > 0 {
            shares.append(CategoryShare(title: "macOS e não medido", size: rest, color: DiskPalette.neutral))
        }
        return shares
    }
}

private struct CategoryBar: View {
    let shares: [CategoryShare]
    let free: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { space in
                let total = Double(shares.reduce(free) { $0 + $1.size })
                let width = max(space.size.width - Double(shares.count) * 2, 0)
                HStack(spacing: 2) {
                    ForEach(shares) { share in
                        share.color.frame(width: total > 0 ? width * Double(share.size) / total : 0)
                    }
                    Color.white.opacity(0.1)
                }
            }
            .frame(height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 28), count: 2), alignment: .leading, spacing: 9
            ) {
                ForEach(shares) { share in
                    HStack(spacing: 8) {
                        Circle().fill(share.color).frame(width: 9, height: 9)
                        Text(share.title).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                        Text(DisplayText.size(share.size)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

@MainActor enum HomeText {
    struct Shortcut {
        var section: Screen
        var title: String
        var icon: String
        var tint: Color
        var detail: String
    }

    nonisolated static func headline(_ space: DiskSpace) -> String {
        Double(space.free) < Double(space.total) * 0.1 ? "Seu disco está quase cheio" : "Espaço livre"
    }

    /// Each with what its screen found since the app was opened.
    static func shortcuts(_ state: AppState) -> [Shortcut] {
        let pink = Color(red: 1.0, green: 0.60, blue: 0.82)
        return [
            Shortcut(
                section: .largeFiles, title: "Arquivos grandes", icon: "doc.on.doc", tint: Theme.amber,
                detail: state.files.result.map(found) ?? "Os que mais ocupam nas pastas que você escolher"),
            Shortcut(
                section: .duplicates, title: "Duplicados", icon: "square.on.square", tint: pink,
                detail: state.duplicates.result.map {
                    $0.groups.count == 1 ? "1 grupo de cópias" : "\($0.groups.count) grupos de cópias"
                } ?? "Arquivos com o mesmo conteúdo"),
            Shortcut(
                section: .downloads, title: "Downloads", icon: "arrow.down.circle", tint: Theme.amber,
                detail: state.downloads.result.map(found) ?? "O que você baixou e talvez não use mais"),
            Shortcut(
                section: .projects, title: "Projetos parados", icon: "hammer", tint: Theme.lavender,
                detail: "Dependências que dá para baixar de novo"),
            Shortcut(
                section: .junk, title: "Lixo e caches", icon: "eraser", tint: Theme.lime,
                detail: state.junk.found.map {
                    $0.isEmpty ? "Nada para limpar" : "Encontrado: " + CleanupText.upTo($0.size)
                } ?? "Caches, logs e instaladores antigos"),
            Shortcut(
                section: .diskMap, title: "Mapa do disco", icon: "rectangle.3.group", tint: DiskPalette.colors[1],
                detail: "O tamanho de cada pasta, lado a lado"),
        ]
    }

    private static func found(_ result: FileScanResult) -> String {
        FileText.files(result.files.count) + ", " + FileText.total(result.files)
    }
}
