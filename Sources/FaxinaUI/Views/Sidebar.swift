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
        (nil, [Entry(title: "Início", icon: "house")]),
        (
            "Desenvolvimento",
            [Entry(title: "Projetos parados", icon: "hammer", section: .projects)]
        ),
        (
            "Limpeza",
            [
                Entry(title: "Lixo e caches", icon: "eraser"),
                Entry(title: "Lixeiras", icon: "trash", section: .trash),
                Entry(title: "Downloads", icon: "arrow.down.circle", section: .downloads),
            ]
        ),
        (
            "Arquivos",
            [
                Entry(title: "Arquivos grandes", icon: "doc.on.doc", section: .largeFiles),
                Entry(title: "Duplicados", icon: "square.on.square", section: .duplicates),
                Entry(title: "Mapa do disco", icon: "rectangle.3.group"),
                Entry(title: "Vídeos entregues", icon: "film"),
            ]
        ),
        (
            "Aplicativos",
            [
                Entry(title: "Atualizações", icon: "arrow.triangle.2.circlepath"),
                Entry(title: "Desinstalar", icon: "macwindow"),
                Entry(title: "Itens de início", icon: "power"),
            ]
        ),
        (
            "Monitor",
            [
                Entry(title: "Ao vivo", icon: "waveform.path.ecg"),
                Entry(title: "Bateria", icon: "battery.75percent"),
                Entry(title: "Rede", icon: "wifi"),
            ]
        ),
    ]

    /// Always in sight, whatever the height of the window.
    private static let footer = [
        Entry(title: "Alertas", icon: "bell"),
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
            FreeSpace().padding(16)
        }
        .frame(width: 240)
        .background(Color.black.opacity(0.16))
        .overlay(alignment: .trailing) { Theme.cardStroke.frame(width: 1) }
    }

    private func row(_ entry: Entry) -> some View {
        let selected = entry.section == state.section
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
    @State private var free: Int64?
    @State private var used = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let free {
                Text("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) livres")
                    .font(.system(size: 12, weight: .semibold))
                ProgressView(value: used).tint(Theme.lavender)
            }
        }
        .task {
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
            let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys)
            if let available = values?.volumeAvailableCapacityForImportantUsage,
                let total = values?.volumeTotalCapacity, total > 0
            {
                free = available
                used = min(max(1 - Double(available) / Double(total), 0), 1)
            }
        }
    }
}
