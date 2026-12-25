import FaxinaCore
import SwiftUI

enum DiskPalette {
    static let colors = [
        Color(red: 1.0, green: 0.57, blue: 0.49), Color(red: 0.48, green: 0.71, blue: 1.0),
        Color(red: 1.0, green: 0.77, blue: 0.42), Color(red: 0.96, green: 0.61, blue: 0.83),
        Color(red: 0.72, green: 0.65, blue: 1.0), Color(red: 0.47, green: 0.87, blue: 0.80),
    ]
    /// Of what is not a folder to look into.
    static let neutral = Color(red: 0.70, green: 0.72, blue: 0.80)

    static func color(_ block: DiskBlock) -> Color {
        if case .folder = block.kind { colors[block.position % colors.count] } else { neutral }
    }
}

extension DiskCategory {
    var title: String {
        switch self {
        case .videos: "Vídeos"
        case .projects: "Projetos"
        case .applications: "Aplicativos"
        case .photosAndDocuments: "Fotos e documentos"
        case .other: "Caches e outros"
        }
    }

    var color: Color {
        switch self {
        case .videos: DiskPalette.colors[0]
        case .projects: DiskPalette.colors[1]
        case .applications: DiskPalette.colors[2]
        case .photosAndDocuments: DiskPalette.colors[3]
        case .other: DiskPalette.colors[5]
        }
    }
}

enum DiskText {
    static let privacy =
        "Lê só nomes e tamanhos, e nada sai do Mac. O macOS pode pedir acesso à Mesa, aos Documentos "
        + "e aos Downloads. As pastas protegidas nos Ajustes não são lidas."

    static func when(_ date: Date, outdated: Bool) -> String {
        "Medido às \(date.formatted(date: .omitted, time: .shortened))"
            + (outdated ? ", antes da última remoção." : ".")
    }

    static func reason(_ status: DiskUsage.Status) -> String? {
        switch status {
        case .read: nil
        case .protected: "Protegida, não lida"
        case .needsAccess: "Pede Acesso Total ao Disco"
        case .unreadable: "Não foi possível ler"
        }
    }
}

/// What the measure left out.
struct DiskNotes: View {
    let usage: DiskUsage

    var body: some View {
        if usage.limited || usage.unreadable > 0 {
            VStack(alignment: .leading, spacing: 6) {
                if usage.unreadable > 0 {
                    Text(
                        usage.unreadable == 1
                            ? "1 pasta não pôde ser lida." : "\(usage.unreadable) pastas não puderam ser lidas."
                    )
                    .foregroundStyle(Theme.amber)
                }
                if usage.limited {
                    HStack(spacing: 12) {
                        Text(
                            "Medir a Biblioteca, a Lixeira e as bibliotecas de fotos e de música pede o Acesso "
                                + "Total ao Disco. Por enquanto, elas ficam em “macOS e não medido”."
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        FullDiskAccessButton()
                    }
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
        }
    }
}
