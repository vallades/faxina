import AppKit
import FaxinaCore
import SwiftUI

/// Rectangles in proportion to the space each folder takes. Only shows.
struct DiskMapView: View {
    let state: AppState

    private var model: DiskModel { state.disk }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
                    .padding([.horizontal, .top], 24)
            }
            Group {
                switch model.phase {
                case .idle: start
                case .scanning:
                    CleanupProgressView(title: "Medindo o disco…", progress: model.progress) { model.reset() }
                case .results(let usage, let space, let date): map(usage, space, date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                title: "Mapa do disco",
                subtitle: "Mostra quanto espaço ocupam a sua pasta pessoal e os Aplicativos. "
                    + "Só mede: nada sai do lugar.")
            Spacer(minLength: 0)
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(DiskPalette.colors[1])
                .accessibilityHidden(true)
            Text(DiskText.privacy)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Spacer(minLength: 0)
            RoundButton(title: "Medir") {
                Task { await model.scan() }
            }
        }
        .padding(24)
    }

    private func map(_ usage: DiskUsage, _ space: DiskSpace?, _ date: Date) -> some View {
        let index = model.trail.last ?? 0
        let blocks = DiskBlock.all(of: index, in: usage, space: space)
        return VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(
                title: "Mapa do disco",
                subtitle: "Quanto maior o bloco, mais espaço a pasta ocupa. Clique para ver o que há dentro. "
                    + DiskText.when(date, outdated: model.isOutdated))
            HStack(spacing: 8) {
                trail(usage)
                Spacer(minLength: 0)
                Button("Medir de novo") {
                    Task { await model.scan() }
                }
                .buttonStyle(CapsuleButtonStyle())
                Button("Mostrar no Finder") {
                    // Opening it could start an app, when the folder is a document of one.
                    NSWorkspace.shared.activateFileViewerSelecting([
                        URL(fileURLWithPath: usage.folders[index].path, isDirectory: true)
                    ])
                }
                .buttonStyle(CapsuleButtonStyle())
            }
            HStack(alignment: .top, spacing: 14) {
                DiskMapCanvas(blocks: DiskBlock.drawn(blocks)) { model.enter($0) }
                side(usage, blocks, total: blocks.reduce(0) { $0 + $1.size }).frame(width: 236)
            }
            DiskNotes(usage: usage)
        }
        .padding(24)
    }

    /// The last levels: a deep folder would not fit.
    private func trail(_ usage: DiskUsage) -> some View {
        let levels = Array(model.trail.enumerated())
        let shown = levels.count > 4 ? [levels[0]] + levels.suffix(3) : levels
        return HStack(spacing: 4) {
            ForEach(shown, id: \.offset) { level, folder in
                if level > 0 {
                    Image(systemName: levels.count > 4 && level == levels.count - 3 ? "ellipsis" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                }
                Button {
                    model.goBack(to: level)
                } label: {
                    Text(
                        level == 0
                            ? "Disco do Mac"
                            : level == 1
                                ? DiskBlock.homeTitle(usage.folders[folder].name)
                                : DisplayText.printable(usage.folders[folder].name)
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Color.white.opacity(level == levels.count - 1 ? 0.2 : 0.08),
                        in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func side(_ usage: DiskUsage, _ blocks: [DiskBlock], total: Int64) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.trail.count == 1 ? "Em uso no disco" : "Nesta pasta")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                Text(DisplayText.size(total)).font(.system(size: 24, weight: .bold)).monospacedDigit()
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(blocks) { line($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 16)
    }

    private func line(_ block: DiskBlock) -> some View {
        DiskBlockButton(block: block, enter: model.enter) {
            HStack(spacing: 8) {
                Circle()
                    .fill(block.status == .read ? DiskPalette.color(block) : Color.white.opacity(0.25))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(block.title)
                        .font(.system(size: 13))
                        .lineLimit(block.kind == .rest ? 2 : 1)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    if let reason = DiskText.reason(block.status) {
                        Text(reason).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if block.status == .read {
                    Text(DisplayText.size(block.size)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .opacity(block.canEnter ? 0.8 : 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .help(block.title)
        .accessibilityElement(children: .combine)
    }
}

/// A button only when there is something to enter.
private struct DiskBlockButton<Label: View>: View {
    let block: DiskBlock
    let enter: (Int) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        if block.canEnter, case .folder(let index) = block.kind {
            Button { enter(index) } label: { label }.buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// The rectangles.
struct DiskMapCanvas: View {
    let blocks: [DiskBlock]
    let enter: (Int) -> Void

    var body: some View {
        GeometryReader { space in
            let rects = Treemap.layout(
                blocks.map { Double($0.size) }, in: CGRect(origin: .zero, size: space.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(blocks, rects)), id: \.0.id) { block, rect in
                    rectangle(block, rect)
                }
            }
        }
        .overlay {
            if blocks.isEmpty {
                Text("Nada para mostrar aqui").font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func rectangle(_ block: DiskBlock, _ rect: CGRect) -> some View {
        let inner = rect.insetBy(dx: min(3, rect.width / 4), dy: min(3, rect.height / 4))
        let size = DisplayText.size(block.size)
        return DiskBlockButton(block: block, enter: enter) {
            RoundedRectangle(cornerRadius: min(16, min(inner.width, inner.height) / 4))
                .fill(DiskPalette.color(block))
                .overlay(alignment: .bottomLeading) {
                    if inner.width >= 74, inner.height >= 46 {
                        let large = inner.width >= 150 && inner.height >= 90
                        VStack(alignment: .leading, spacing: 1) {
                            Text(block.title).font(.system(size: large ? 14 : 11, weight: .medium))
                            Text(size).font(.system(size: large ? 24 : 13, weight: .bold)).monospacedDigit()
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(Theme.ink)
                        .padding(large ? 12 : 8)
                    }
                }
                .contentShape(Rectangle())
        }
        .frame(width: max(inner.width, 0), height: max(inner.height, 0))
        .offset(x: inner.minX, y: inner.minY)
        .help("\(block.title): \(size)")
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(block.canEnter ? .isButton : [])
        .accessibilityAction { if case .folder(let index) = block.kind { enter(index) } }
        .accessibilityLabel("\(block.title), \(size)")
    }
}
