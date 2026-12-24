import ArgumentParser
import FaxinaCore
import Foundation

struct ApplyCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Remove as pastas de um plano, depois de conferir tudo de novo e pedir confirmação."
    )

    private static let confirmation = "apagar"

    @Argument(help: "Id ou caminho do plano (obrigatório).")
    var plan: String

    @Flag(name: .long, help: "Simulação: mostra o que seria feito, sem mexer em nada.")
    var dryRun = false

    @Option(name: .long, help: "Pasta permitida (pode repetir). Substitui as raízes da configuração.")
    var root: [String] = []

    @Option(name: .long, help: "Arquivo de configuração a usar.")
    var config: String?

    func run() async throws {
        guard getuid() != 0, geteuid() != 0 else {
            throw ValidationError("Não rode o apply como administrador.")
        }
        // Asked first: nothing is scanned for a confirmation that cannot happen.
        guard dryRun || (isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0) else {
            throw ValidationError("O apply pede confirmação: rode num terminal, ou use --dry-run.")
        }

        let effective = try effectiveConfig()
        let saved = try PlanStore().load(plan)

        let applier = Applier(config: effective)
        let progress = ProgressLine()
        let review: Review
        do {
            review = try await applier.review(saved, progress: { progress.show($0) })
        } catch {
            progress.finish()
            throw error
        }
        progress.finish()

        print(Report.review(review, dryRun: dryRun))
        if dryRun || review.items.isEmpty { return }

        // Restated next to the prompt: a long list may have scrolled away.
        print("\n" + Report.totals(review))
        print("Digite \(Self.confirmation) para confirmar: ", terminator: "")
        fflush(stdout)
        // Nothing typed before the question was asked counts as an answer.
        tcflush(STDIN_FILENO, TCIFLUSH)
        guard readLine()?.trimmingCharacters(in: .whitespaces) == Self.confirmation else {
            print("Cancelado. Nada foi alterado.")
            throw ExitCode.failure
        }

        // The prompt may have waited a long time, and a folder protected meanwhile
        // must count.
        guard try effectiveConfig() == effective else {
            print("A configuração mudou desde a conferência. Nada foi alterado: rode o apply de novo.")
            throw ExitCode.failure
        }

        let results: [ApplyResult]
        do {
            results = try await applier.apply(review, progress: { progress.show($0) })
        } catch {
            progress.finish()
            if case ApplyError.historyUnavailable(_, let done) = error { print(Report.results(done)) }
            throw error
        }
        progress.finish()
        print(Report.results(results))
        let incomplete = results.contains {
            switch $0.outcome {
            case .deleted, .trashed: false
            case .refused, .failed, .partial: true
            }
        }
        if incomplete { throw ExitCode.failure }
    }

    private func effectiveConfig() throws -> Config {
        var effective = try ConfigStore.loadForApply(from: configURL(config))
        if !root.isEmpty { effective.roots = try root.map { try ConfigStore.absolutePath($0) } }
        try ConfigStore.validate(effective)
        return effective
    }
}
