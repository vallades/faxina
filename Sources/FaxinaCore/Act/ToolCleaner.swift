import Foundation

public struct ToolReview: Sendable, Equatable {
    public var items: [ToolItem]
    public var refused: [Refusal]

    public init(items: [ToolItem], refused: [Refusal]) {
        self.items = items
        self.refused = refused
    }
}

public struct ToolResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case cleaned
        /// Did not run.
        case refused(String)
        /// The command ran and did not succeed. It may have freed something.
        case failed(String)
    }

    public var item: ToolItem
    public var outcome: Outcome
    /// Measured before and after.
    public var freed: Int64

    public init(item: ToolItem, outcome: Outcome, freed: Int64 = 0) {
        self.item = item
        self.outcome = outcome
        self.freed = freed
    }
}

/// Runs the commands that `ToolScanner` proposes, and nothing else: one runs when it was
/// confirmed **and** the scanner still proposes the same. Faxina itself removes nothing
/// here.
public struct ToolCleaner: Sendable {
    public enum Failure: Error, Sendable, LocalizedError {
        /// `done` is what had already run when the history stopped working.
        case historyUnavailable(String, done: [ToolResult])

        public var errorDescription: String? {
            switch self {
            case .historyUnavailable(let detail, _):
                "Não foi possível gravar o histórico, então nenhum outro comando foi executado: \(detail)"
            }
        }
    }

    /// Marks these entries in the history.
    static let planID = "ferramentas"

    public let config: Config
    private let scanner: ToolScanner
    private let history: HistoryStore
    private let inUse: InUseGuard
    /// Test hook: called after the history entry, right before the last check.
    private let willRun: @Sendable () -> Void

    public init(config: Config, home: URL, history: HistoryStore, programFolders: [String]? = nil) {
        self.init(
            config: config, scanner: ToolScanner(config: config, home: home, programFolders: programFolders),
            history: history)
    }

    init(
        config: Config, scanner: ToolScanner, history: HistoryStore, inUse: InUseGuard = InUseGuard(),
        willRun: @escaping @Sendable () -> Void = {}
    ) {
        self.config = config
        self.scanner = scanner
        self.history = history
        self.inUse = inUse
        self.willRun = willRun
    }

    /// Simulates again, and says what `apply` would run. Nothing is removed.
    public func review(_ items: [ToolItem]) throws -> ToolReview {
        let processes = try inUse.snapshot()
        var review = ToolReview(items: [], refused: [])
        var seen = Set<String>()
        for item in items where seen.insert(item.id).inserted {
            try Task.checkCancellation()
            do {
                let now = try scanner.refresh(item)
                try refuseUse(now, processes)
                review.items.append(now)
            } catch let error as CancellationError {
                throw error
            } catch {
                review.refused.append(Refusal(path: item.folder, reason: Self.sentence(error)))
            }
        }
        return review
    }

    /// Runs what was confirmed, simulating each one again right before. When the task is
    /// cancelled it stops between two commands, and the ones not reached have no result.
    public func apply(_ confirmed: ToolReview, progress: (@Sendable (String) -> Void)? = nil) throws -> [ToolResult] {
        var results: [ToolResult] = []
        for (index, item) in confirmed.items.enumerated() {
            if Task.isCancelled { break }
            progress?("\(index + 1)/\(confirmed.items.count): \(item.command)")
            do {
                results.append(try run(item))
            } catch let failure as HistoryFailure {
                if let result = failure.result { results.append(result) }
                throw Failure.historyUnavailable(failure.detail, done: results)
            }
        }
        return results
    }

    private func run(_ item: ToolItem) throws -> ToolResult {
        do {
            let now = try scanner.refresh(item)
            guard now.program == item.program, now.arguments == item.arguments, now.folder == item.folder,
                now.directory == item.directory, Self.same(now.identity, item.identity), now.server == item.server,
                Set(now.removals).isSubset(of: item.removals)
            else { throw ToolError("mudou desde a conferência") }
            try refuseUse(item, try inUse.snapshot())
        } catch is CancellationError {
            return ToolResult(item: item, outcome: .refused("Não executado: a limpeza parou antes."))
        } catch {
            return ToolResult(item: item, outcome: .refused(Self.sentence(error)))
        }

        let before = size(item)
        var record = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: Self.planID, ruleID: item.tool.rawValue,
            path: item.folder, action: .delete, size: item.size ?? 0, outcome: .started,
            detail: "Comando: " + item.command)
        try write(record, after: nil)

        willRun()
        var result = ToolResult(item: item, outcome: .cleaned)
        var ran = false
        do {
            guard try scanner.runner.program(item.tool.programName) == item.program,
                Self.same(try ToolScanner.identity(item.folder), item.identity)
            else { throw ToolError("mudou desde a conferência") }
            ran = true
            let output = try scanner.runner.run(
                item.program, item.arguments, in: item.directory, limit: .command, network: item.tool == .gitLFS,
                extra: item.tool.environment)
            if output.status != 0 {
                result.outcome = .failed(Self.explain(item, output))
            }
        } catch {
            result.outcome = ran ? .failed(Self.sentence(error)) : .refused(Self.sentence(error))
        }
        if ran { result.freed = max(before - size(item), 0) }

        record.date = Date()
        record.size = result.freed
        switch result.outcome {
        case .cleaned: record.outcome = .deleted
        case .failed(let reason), .refused(let reason):
            record.outcome = result.freed > 0 ? .partial : .failed
            record.detail = "Comando: \(item.command). \(reason)"
        }
        try write(record, after: result)
        return result
    }

    /// The same folder. What is inside may change: a tool writes there all the time, and
    /// everything in it can go.
    private static func same(_ one: FileIdentity, _ other: FileIdentity) -> Bool {
        one.device == other.device && one.inode == other.inode
    }

    private static func explain(_ item: ToolItem, _ output: ProcessRunner.Output) -> String {
        let text = String(decoding: output.stdout + output.stderr, as: UTF8.self)
        if item.tool == .gitLFS, text.contains("missing on remote") {
            return "O servidor não tem uma cópia de todos os arquivos, então o Git LFS não apagou nenhum. "
                + "Acontece com versões que nunca foram enviadas."
        }
        return "O \(item.tool.programName) terminou com erro (código \(output.status))."
    }

    /// What the command acts on, by its size now.
    private func size(_ item: ToolItem) -> Int64 {
        let paths = item.tool == .homebrew ? item.removals : [item.folder]
        let meter = RealSizeMeter()
        return paths.reduce(0) { $0 + ((try? meter.measure(URL(fileURLWithPath: $1)))?.real ?? 0) }
    }

    private func refuseUse(_ item: ToolItem, _ processes: InUseSnapshot) throws {
        let folders = item.tool == .homebrew
            ? item.removals + [item.directory + "/Library/Caches/Homebrew"] : [item.folder]
        for folder in folders {
            if let process = processes.users(of: folder, project: folder).first {
                throw InUseError(process.refusal)
            }
        }
        if item.tool == .gitLFS, case .success = SafetyFS.lstat(item.directory + "/.git/index.lock") {
            throw ToolError("o Git está trabalhando neste repositório")
        }
    }

    private struct HistoryFailure: Error {
        var detail: String
        var result: ToolResult?
    }

    private func write(_ entry: HistoryEntry, after result: ToolResult?) throws {
        do {
            try history.append(entry)
        } catch {
            throw HistoryFailure(detail: ToolScanner.describe(error), result: result)
        }
    }

    private static func sentence(_ error: any Error) -> String {
        guard let error = error as? ToolError else { return ToolScanner.describe(error) }
        return "Fica como está: \(error.message)."
    }
}
