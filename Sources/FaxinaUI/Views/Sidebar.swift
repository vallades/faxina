import FaxinaCore
import SwiftUI

/// The whole menu of the prototype. What has no screen yet is disabled.
struct Sidebar: View {
    let state: AppState

    private struct Entry: Identifiable {
        let title: String
        let icon: String
        var section: Screen?
        var id: String { title }
    }

    private static let groups: [(title: String?, entries: [Entry])] = [
        (nil, [Entry(title: "Início", icon: "house", section: .home)]),
        (
            "Desenvolvimento",
            [
                Entry(title: "Projetos parados", icon: "hammer", section: .projects),
                Entry(title: "Caches e Git LFS", icon: "terminal", section: .tools),
            ]
        ),
        (
            "Limpeza",
            [
                Entry(title: "Lixo e caches", icon: "eraser", section: .junk),
                Entry(title: "Lixeiras", icon: "trash", section: .trash),
                Entry(title: "Downloads", icon: "arrow.down.circle", section: .downloads),
            ]
        ),
        (
            "Arquivos",
            [
                Entry(title: "Arquivos grandes", icon: "doc.on.doc", section: .largeFiles),
                Entry(title: "Duplicados", icon: "square.on.square", section: .duplicates),
                Entry(title: "Mapa do disco", icon: "rectangle.3.group", section: .diskMap),
                Entry(title: "Arquivar", icon: "externaldrive", section: .archive),
            ]
        ),
        (
            "Aplicativos",
            [
                Entry(title: "Atualizações", icon: "arrow.triangle.2.circlepath", section: .updates),
                Entry(title: "Desinstalar", icon: "macwindow", section: .uninstall),
                Entry(title: "Itens de início", icon: "power", section: .launchItems),
            ]
        ),
        (
            "Monitor",
            [
                Entry(title: "Ao vivo", icon: "waveform.path.ecg", section: .live),
                Entry(title: "Bateria", icon: "battery.75percent", section: .battery),
                Entry(title: "Rede", icon: "wifi", section: .network),
            ]
        ),
    ]

    /// Always in sight, whatever the height of the window.
    private static let footer = [
        Entry(title: "Alertas", icon: "bell", section: .alerts),
        Entry(title: "Histórico", icon: "clock.arrow.circlepath", section: .history),
        Entry(title: "Ajustes", icon: "slider.horizontal.3", section: .settings),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(Self.groups.enumerated()), id: \.offset) { _, group in
                        if let title = group.title {
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.secondaryText)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 2)
                        } else {
                            Spacer().frame(height: 8)
                        }
                        ForEach(group.entries) { entry in
                            row(entry)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
            }
            Theme.cardStroke.frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Self.footer) { entry in
                    row(entry)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            FreeSpace(model: state.disk).padding(16)
        }
        .frame(width: 240)
        .background(Color.black.opacity(0.16))
        .overlay(alignment: .trailing) { Theme.cardStroke.frame(width: 1) }
    }

    private func row(_ entry: Entry) -> some View {
        // The smart scan belongs to the first screen.
        let selected = entry.section == (state.section == .smartScan ? .home : state.section)
        return Button {
            if let section = entry.section { state.section = section }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.icon).frame(width: 18)
                Text(entry.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.section == nil {
                    Text("em breve").font(.system(size: 9, weight: .semibold)).opacity(0.8)
                }
                if entry.section == .alerts, state.waitingCount > 0 {
                    let count = state.waitingCount
                    Text("\(count)")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .background(Theme.amber, in: Capsule())
                        .accessibilityLabel(count == 1 ? "1 aberto" : "\(count) abertos")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(entry.section == nil ? 0.4 : 1)
        .disabled(entry.section == nil)
    }
}

/// Free space on the startup volume, as the Finder counts it.
private struct FreeSpace: View {
    let model: DiskModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let space = model.space {
                Text("\(DisplayText.size(space.free)) livres").font(.system(size: 12, weight: .semibold))
                ProgressView(value: Double(space.used), total: Double(space.total)).tint(Theme.lavender)
            }
        }
        .whileVisible {
            while !Task.isCancelled {
                await model.readSpace()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}
