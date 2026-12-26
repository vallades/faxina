import FaxinaCore
import Foundation

/// What an assistant gets to know. It may run anywhere, so this is what leaves the Mac:
/// only the fields written here, and never a text made by another part of Faxina, which
/// may quote whole paths.
struct Answer: Sendable {
    /// Both ways to write the home folder, in parts and without case.
    private let homes: [[String]]
    private let rules: [String: Rule]
    private let now: Date

    init(home: URL, rules: [Rule], now: Date = Date()) {
        var homes = [home.path]
        if let physical = realpath(home.path, nil) {
            homes.append(String(cString: physical))
            free(physical)
        }
        self.homes = homes.map { Self.parts($0).map(Self.folded) }.filter { !$0.isEmpty }
        self.rules = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.now = now
    }

    /// `nil` when no rule in use knows it: the plan is a file, and may say anything.
    func item(_ candidate: Candidate) -> JSON? {
        guard let rule = rules[candidate.ruleID] else { return nil }
        let days = Int(min(max(now.timeIntervalSince(candidate.lastActivity) / 86_400, 0), 1_000_000))
        var fields: [String: JSON] = [
            "id": .string(id(candidate)),
            "caminho": .string(place(candidate.path)),
            "tipo": .string(Self.clean(rule.match.dirName)),
            "bytes": .int(Int(candidate.realSize)),
            "tamanho": .string(DisplayText.size(candidate.realSize)),
            "dias_parado": .int(days),
            "acao": candidate.proposedAction == .delete ? "apagar de vez" : "mandar para a Lixeira",
        ]
        fields["como_recriar"] = rule.regenerate.map { .string(Self.clean($0)) }
        return .object(fields)
    }

    /// Not the one in the plan: that comes from the whole path, and whoever guesses the name of
    /// the home folder could check the guess with it.
    func id(_ candidate: Candidate) -> String {
        DependencyScanner.candidateID(ruleID: candidate.ruleID, path: written(candidate.path))
    }

    /// With `~` for the home folder, however it is written: its name is the person's.
    func place(_ path: String) -> String { Self.clean(written(path)) }

    private func written(_ path: String) -> String {
        let parts = Self.parts(path)
        let folded = parts.map(Self.folded)
        let data = ["system", "volumes", "data"]
        for home in homes {
            for start in [home, data + home] where folded.starts(with: start) {
                return (["~"] + parts.dropFirst(start.count)).joined(separator: "/")
            }
        }
        // A copy of the home folder in another place, such as a disk: only its name is hidden.
        var shown = parts
        for home in homes where folded.count >= home.count {
            for start in 0...(folded.count - home.count) where Array(folded[start..<(start + home.count)]) == home {
                shown[start + home.count - 1] = "(pasta pessoal)"
            }
        }
        return "/" + shown.joined(separator: "/")
    }

    private static func parts(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }.filter { $0 != "." }
    }

    private static func folded(_ part: String) -> String { part.folding(options: .caseInsensitive, locale: nil) }

    /// A name chosen by others: without marks nobody sees, where a text may hide, and short.
    static func clean(_ text: String, limit: Int = 400) -> String {
        var scalars: [Unicode.Scalar] = []
        for scalar in text.unicodeScalars {
            // Variation selectors only choose how the one before is drawn.
            if (0xFE00...0xFE0F).contains(scalar.value) || (0xE0100...0xE01EF).contains(scalar.value) { continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                scalars.append("?")
            default:
                // U+2800 is a blank that does not count as one.
                let isHidden = scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800
                scalars.append(isHidden ? "?" : scalar)
            }
        }
        if scalars.count > limit {
            let half = (limit - 1) / 2
            scalars = scalars.prefix(half) + ["…"] + scalars.suffix(half)
        }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars)
        return String(result)
    }
}
