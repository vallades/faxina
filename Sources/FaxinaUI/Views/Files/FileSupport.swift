import FaxinaCore
import SwiftUI

extension FileKind {
    var title: String {
        switch self {
        case .video: "Vídeo"
        case .image: "Imagem"
        case .audio: "Áudio"
        case .archive: "Compactado"
        case .installer: "Instalador"
        case .document: "Documento"
        case .other: "Outro"
        }
    }

    var icon: String {
        switch self {
        case .video: "film"
        case .image: "photo"
        case .audio: "music.note"
        case .archive: "archivebox"
        case .installer: "shippingbox"
        case .document: "doc.text"
        case .other: "doc"
        }
    }

    var tint: Color {
        switch self {
        case .video: Color(red: 1.0, green: 0.57, blue: 0.49)
        case .image: Color(red: 0.96, green: 0.61, blue: 0.83)
        case .audio: Color(red: 0.72, green: 0.65, blue: 1.0)
        case .archive: Color(red: 1.0, green: 0.77, blue: 0.42)
        case .installer: Color(red: 0.47, green: 0.87, blue: 0.80)
        case .document: Color(red: 0.48, green: 0.71, blue: 1.0)
        case .other: Color(white: 0.75)
        }
    }
}

enum FileText {
    static func files(_ count: Int) -> String {
        count == 1 ? "1 arquivo" : "\(count) arquivos"
    }

    /// Says "sem abrir" only when the system knows when it was last opened.
    static func age(_ file: FoundFile, now: Date = Date()) -> String {
        if let used = file.lastUsed, used >= file.modified { return "sem abrir " + since(used, now: now) }
        return "alterado " + since(file.modified, now: now)
    }

    private static func since(_ date: Date, now: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date, to: now)
        let years = parts.year ?? 0
        let months = parts.month ?? 0
        let days = parts.day ?? 0
        let year = years == 1 ? "1 ano" : "\(years) anos"
        let month = months == 1 ? "1 mês" : "\(months) meses"
        if years > 0 { return "há " + (months > 0 ? "\(year) e \(month)" : year) }
        if months > 0 { return "há " + month }
        if days > 0 { return "há " + (days == 1 ? "1 dia" : "\(days) dias") }
        return "há menos de um dia"
    }

    /// Blocks shared among the files count once.
    static func total(_ files: [FoundFile]) -> String {
        "até " + DisplayText.size(FoundFile.space(of: files))
    }
}

extension FileKind {
    /// Name of a group of files.
    var plural: String {
        switch self {
        case .video: "Vídeos"
        case .image: "Imagens"
        case .audio: "Áudios"
        case .archive: "Compactados"
        case .installer: "Instaladores"
        case .document: "Documentos"
        case .other: "Outros"
        }
    }
}

struct KindIcon: View {
    let kind: FileKind
    var side: CGFloat = 30

    var body: some View {
        Image(systemName: kind.icon)
            .font(.system(size: side * 0.45))
            .foregroundStyle(Theme.ink)
            .frame(width: side, height: side)
            .background(kind.tint, in: RoundedRectangle(cornerRadius: side * 0.27))
            .accessibilityHidden(true)
    }
}

/// A small symbol that acts on one row.
struct RowButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// What the scan read, and what it could not.
struct ScanNotes: View {
    let summary: String
    let refusedRoots: [Refusal]
    let unreadable: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary)
            ForEach(refusedRoots, id: \.path) { root in
                Text("Não verificada: \(DisplayText.path(root.path)) (\(DisplayText.printable(root.reason))).")
                    .foregroundStyle(Theme.amber)
            }
            if !unreadable.isEmpty {
                Text("Pastas que o macOS não deixou ler: \(unreadable.count).")
                    .foregroundStyle(Theme.amber)
                    .help(unreadable.prefix(20).map(DisplayText.path).joined(separator: "\n"))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondaryText)
    }
}
