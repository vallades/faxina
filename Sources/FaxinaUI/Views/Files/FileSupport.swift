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

    static func total(_ files: [FoundFile]) -> String {
        "até " + DisplayText.size(files.reduce(0) { $0 + $1.size })
    }
}
