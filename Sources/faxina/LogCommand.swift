import ArgumentParser
import FaxinaCore
import Foundation

struct LogCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "log",
        abstract: "Lista o que já foi removido, do mais recente ao mais antigo."
    )

    @Option(name: .long, parsing: .unconditional, help: "Mostra só as <limit> remoções mais recentes.")
    var limit: Int?

    func validate() throws {
        if let limit, limit < 1 {
            throw ValidationError("--limit precisa ser pelo menos 1.")
        }
    }

    func run() throws {
        print(Self.listing(of: try HistoryStore().entries(), limit: limit))
    }

    /// `entries` come oldest first, as `HistoryStore` returns them.
    static func listing(of entries: [HistoryEntry], limit: Int?) -> String {
        let removals = HistoryStore.latestPerOperation(entries)
        guard !removals.isEmpty else { return "Nenhuma remoção registrada." }
        let shown = Array(removals.prefix(limit ?? removals.count))

        let rows = [["DATA", "RESULTADO", "TAMANHO", "CAMINHO"]]
            + shown.map { [DisplayText.dateTime($0.date), name(of: $0), DisplayText.size($0.size), DisplayText.path($0.path)] }
        let formatted = table(rows, rightAligned: [2])

        var lines = [formatted[0]]
        for (line, entry) in zip(formatted.dropFirst(), shown) {
            lines.append(line)
            if let trashPath = entry.trashPath {
                lines.append("      na Lixeira em: \(DisplayText.path(trashPath))")
            }
            if let detail = entry.detail {
                lines.append("      detalhe: \(printable(detail))")
            }
        }
        if shown.count < removals.count {
            let hidden = removals.count - shown.count
            lines += ["", "Remoções não mostradas: \(hidden) (aumente ou remova --limit)."]
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Formatting

    private static func name(of entry: HistoryEntry) -> String {
        switch entry.outcome {
        case .started: "em andamento ou interrompido"
        case .deleted: entry.ranCommand ? "limpo pelo próprio programa" : "apagado"
        case .trashed: "na Lixeira"
        case .done: entry.action == .archive ? "copiado para o HD" : (entry.action == .turnOn ? "ligado" : "desligado")
        case .failed: "falhou"
        case .partial: entry.action == .trash ? "na Lixeira, confira" : (entry.ranCommand ? "limpo em parte" : "apagado em parte")
        }
    }

    /// Pads every column but the last one.
    private static func table(_ rows: [[String]], rightAligned: Set<Int>) -> [String] {
        guard let columns = rows.first?.count else { return [] }
        let widths = (0..<columns).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            let cells = row.enumerated().map { column, cell -> String in
                let padding = String(repeating: " ", count: widths[column] - cell.count)
                if rightAligned.contains(column) { return padding + cell }
                return column == columns - 1 ? cell : cell + padding
            }
            return "  " + cells.joined(separator: "  ")
        }
    }
}
