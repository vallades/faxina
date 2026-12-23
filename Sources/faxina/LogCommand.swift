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
        let removals = latestPerOperation(entries)
        guard !removals.isEmpty else { return "Nenhuma remoção registrada." }
        let shown = Array(removals.prefix(limit ?? removals.count))

        let rows = [["DATA", "RESULTADO", "TAMANHO", "CAMINHO"]]
            + shown.map { [dateTime($0.date), name(of: $0.outcome), size($0.size), path($0.path)] }
        let formatted = table(rows, rightAligned: [2])

        var lines = [formatted[0]]
        for (line, entry) in zip(formatted.dropFirst(), shown) {
            lines.append(line)
            if let trashPath = entry.trashPath {
                lines.append("      na Lixeira em: \(path(trashPath))")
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

    /// One entry per operation (the last one written), newest first.
    private static func latestPerOperation(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        var seen: Set<String> = []
        return entries.reversed().filter { seen.insert($0.operationID).inserted }
    }

    // MARK: - Formatting

    private static func name(of outcome: HistoryEntry.Outcome) -> String {
        switch outcome {
        case .started: "interrompido, confira a pasta"
        case .deleted: "apagado"
        case .trashed: "na Lixeira"
        case .failed: "falhou"
        case .partial: "apagado em parte"
        }
    }

    /// Decimal units, as in Finder, with a decimal comma.
    private static func size(_ bytes: Int64) -> String {
        guard bytes >= 1000 else { return "\(bytes) B" }
        var value = Double(bytes)
        var unit = 0
        let units = ["B", "kB", "MB", "GB", "TB"]
        while value >= 999.95 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") + " " + units[unit]
    }

    private static func path(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return printable(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    private static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter.string(from: date)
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
