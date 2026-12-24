import FaxinaCore
import Foundation

enum Report {
    private static let topCount = 10

    static func summary(of plan: Plan, savedAt url: URL) -> String {
        var lines = ["Varredura concluída. Nada foi alterado nos seus projetos.", ""]
        if plan.candidates.isEmpty {
            lines.append("Nenhuma pasta candidata encontrada.")
        } else {
            lines.append("Por regra:")
            var rows = [["REGRA", "ITENS", "REAL (ATÉ)", "APARENTE"]]
            let groups = Dictionary(grouping: plan.candidates, by: \.ruleID)
                .sorted { (realTotal($0.value), $1.key) > (realTotal($1.value), $0.key) }
            for (rule, items) in groups {
                rows.append([printable(rule), "\(items.count)", size(realTotal(items)), size(apparentTotal(items))])
            }
            rows.append([
                "total", "\(plan.candidates.count)",
                size(realTotal(plan.candidates)), size(apparentTotal(plan.candidates)),
            ])
            lines += table(rows, rightAligned: [1, 2, 3])

            lines += ["", "Maiores itens:"]
            let top = largestFirst(plan.candidates).prefix(topCount).map {
                [size($0.realSize), name(of: proposed($0)), path($0.path)]
            }
            lines += table(top, rightAligned: [0])
        }
        lines += [
            "",
            "Ignorados: \(plan.skipped.count)" + (plan.skipped.isEmpty ? "" : " (veja com --skipped no show)"),
            "",
        ]
        lines += sizeNotes
        lines += [
            "",
            "Plano: \(printable(plan.id))",
            "Salvo em: \(path(url.path))",
            "Detalhes: faxina show \(printable(plan.id))",
        ]
        return lines.joined(separator: "\n")
    }

    static func details(of plan: Plan, limit: Int?, includeSkipped: Bool) -> String {
        var lines = [
            "Plano \(printable(plan.id)), criado em \(dateTime(plan.createdAt))",
            "Raízes: \(plan.roots.map(path).joined(separator: ", "))",
            "Candidatos: \(plan.candidates.count). Real (até): \(size(realTotal(plan.candidates))). "
                + "Aparente: \(size(apparentTotal(plan.candidates))).",
            "",
        ]
        let sorted = largestFirst(plan.candidates)
        let shown = Array(sorted.prefix(limit ?? sorted.count))
        if shown.isEmpty {
            lines.append("Nenhuma pasta candidata neste plano.")
        } else {
            let rows = [["REAL", "AÇÃO", "RISCO", "PARADO DESDE", "CAMINHO"]]
                + shown.map {
                    [
                        size($0.realSize), name(of: proposed($0)), name(of: $0.risk),
                        "\(day($0.lastActivity)) (\(days(from: $0.lastActivity, to: plan.createdAt)))",
                        path($0.path),
                    ]
                }
            let formatted = table(rows, rightAligned: [0])
            lines.append(formatted[0])
            for (line, candidate) in zip(formatted.dropFirst(), shown) {
                lines.append(line)
                if let how = candidate.howToRecreate {
                    lines.append("      como recriar: \(printable(how))")
                }
                lines.append("      motivo: \(printable(candidate.reason))")
            }
            if shown.count < sorted.count {
                lines += ["", "Mais \(sorted.count - shown.count) itens não mostrados (aumente ou remova --limit)."]
            }
        }

        lines.append("")
        if includeSkipped {
            lines.append("Ignorados (\(plan.skipped.count)):")
            for item in plan.skipped {
                lines.append("  \(path(item.path))")
                lines.append("      motivo: \(printable(item.reason))")
            }
        } else if !plan.skipped.isEmpty {
            lines.append("Ignorados: \(plan.skipped.count) (use --skipped para ver os motivos).")
        }
        lines.append("")
        lines += sizeNotes
        lines.append("As ações são propostas: este comando não altera nada. Para agir: faxina apply \(printable(plan.id))")
        return lines.joined(separator: "\n")
    }

    static func totals(_ review: Review) -> String {
        func total(_ action: ActionKind) -> String {
            let items = review.items.filter { $0.action == action }
            return "\(items.count) (até \(size(realTotal(items.map(\.candidate)))))"
        }
        return "Apagar de vez: \(total(.delete)). Mandar para a Lixeira: \(total(.trash))."
    }

    static func review(_ review: Review, dryRun: Bool) -> String {
        var lines = ["Plano \(printable(review.plan.id)), criado em \(dateTime(review.plan.createdAt)). Tudo foi conferido de novo agora."]
        for (action, title) in [(ActionKind.delete, "Será APAGADO de vez"), (.trash, "Vai para a Lixeira")] {
            let items = review.items.filter { $0.action == action }
            guard !items.isEmpty else { continue }
            let total = realTotal(items.map(\.candidate))
            lines += ["", "\(title) (\(items.count), até \(size(total))):"]
            for item in items {
                lines.append("  \(size(item.candidate.realSize))  \(path(item.candidate.path))")
                if let how = item.candidate.howToRecreate { lines.append("      como recriar: \(printable(how))") }
                lines.append("      motivo: \(printable(item.candidate.reason))")
            }
        }
        if !review.refused.isEmpty {
            lines += ["", "Ficam como estão (\(review.refused.count)):"]
            for refusal in review.refused {
                lines.append("  \(path(refusal.path))")
                lines.append("      motivo: \(printable(refusal.reason))")
            }
        }
        lines.append("")
        if review.items.isEmpty {
            lines.append("Nada a fazer.")
        } else if review.items.contains(where: { $0.action == .trash }) {
            lines.append("O que vai para a Lixeira só libera espaço quando ela for esvaziada.")
        }
        if dryRun { lines.append("Simulação: nada foi alterado.") }
        return lines.joined(separator: "\n")
    }

    static func results(_ results: [ApplyResult]) -> String {
        var lines: [String] = [""]
        var deleted: Int64 = 0
        var trashed: Int64 = 0
        for result in results {
            let candidate = result.item.candidate
            let text: String
            switch result.outcome {
            case .deleted:
                deleted += candidate.realSize
                text = "apagado"
            case .trashed:
                trashed += candidate.realSize
                text = "na Lixeira"
            case .refused(let reason): text = "mantido: \(printable(reason))"
            case .failed(let reason): text = "falhou: \(printable(reason))"
            case .partial(let reason): text = "removido em parte, confira a pasta: \(printable(reason))"
            }
            lines.append("  \(path(candidate.path))")
            lines.append("      \(text)")
        }
        lines += ["", "Apagado: até \(size(deleted)). Na Lixeira (ainda ocupa espaço): até \(size(trashed))."]
        lines.append("Histórico: faxina log")
        return lines.joined(separator: "\n")
    }

    private static let sizeNotes = [
        "Os tamanhos são estimativas. \"Real\" conta uma única vez os blocos compartilhados (hard links e",
        "clones APFS) e é um teto: o espaço liberado de fato pode ser menor. \"Aparente\" soma tudo de novo",
        "a cada repetição.",
    ]

    // MARK: - Formatting

    /// What `apply` would do with it: only certain things are deleted for good.
    private static func proposed(_ candidate: Candidate) -> ActionKind {
        Applier.action(planned: candidate, current: candidate) ?? candidate.action
    }

    private static func largestFirst(_ candidates: [Candidate]) -> [Candidate] {
        candidates.sorted { ($0.realSize, $1.path) > ($1.realSize, $0.path) }
    }

    private static func realTotal(_ candidates: [Candidate]) -> Int64 {
        candidates.reduce(0) { $0 + $1.realSize }
    }

    private static func apparentTotal(_ candidates: [Candidate]) -> Int64 {
        candidates.reduce(0) { $0 + $1.apparentSize }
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

    private static func name(of action: ActionKind) -> String {
        switch action {
        case .delete: "apagar"
        case .trash: "lixeira"
        case .clone: "clonar"
        case .archive: "arquivar"
        }
    }

    private static func name(of risk: Risk) -> String {
        switch risk {
        case .low: "baixo"
        case .medium: "médio"
        }
    }

    private static func path(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return printable(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    private static func day(_ date: Date) -> String {
        format(date, "dd/MM/yyyy")
    }

    private static func dateTime(_ date: Date) -> String {
        format(date, "dd/MM/yyyy HH:mm")
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private static func days(from start: Date, to end: Date) -> String {
        let count = max(Int(end.timeIntervalSince(start) / 86_400), 0)
        return count == 1 ? "1 dia" : "\(count) dias"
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
