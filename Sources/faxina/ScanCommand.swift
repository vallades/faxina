import ArgumentParser
import FaxinaCore
import Foundation

struct ScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scan",
        abstract: "Varre as raízes e salva um plano. Não altera nada nos seus projetos."
    )

    @Option(name: .long, help: "Pasta a varrer (pode repetir). Substitui as raízes da configuração.")
    var root: [String] = []

    @Option(name: .long, parsing: .unconditional, help: "Mínimo de dias sem atividade no projeto.")
    var idleDays: Int?

    @Option(name: .long, help: "Arquivo de configuração a usar.")
    var config: String?

    func validate() throws {
        if let idleDays, idleDays < 0 {
            throw ValidationError("--idle-days não pode ser negativo.")
        }
    }

    func run() async throws {
        var effective = try ConfigStore.load(from: configURL(config))
        if let idleDays { effective.idleDays = idleDays }
        if !root.isEmpty {
            effective.roots = try root.map { try ConfigStore.absolutePath($0) }
            for path in effective.roots where !isDirectory(path) {
                throw ValidationError("--root não é uma pasta: \(printable(path))")
            }
        }
        if effective.roots.isEmpty {
            effective.roots = [try firstRoot(for: effective)]
        }
        var seen = Set<String>()
        effective.roots = effective.roots.filter { seen.insert($0).inserted }
        try ConfigStore.validate(effective)

        let missing = effective.roots.filter { !isDirectory($0) }
        for path in missing {
            printError("Aviso: a raiz não existe ou não é uma pasta: \(printable(path))")
        }
        if missing.count == effective.roots.count {
            throw ValidationError("Nenhuma raiz disponível. Use --root ou ajuste \"roots\" na configuração.")
        }

        let progress = ProgressLine()
        let plan: Plan
        do {
            plan = try await DependencyScanner(config: effective).scan(progress: { progress.show($0) })
        } catch {
            progress.finish()
            throw error
        }
        progress.finish()

        let store = PlanStore()
        let url = try store.save(plan)
        store.removeOld(waiting: SuggestionStore())
        print(Report.summary(of: plan, savedAt: url))
    }

    /// First use: no folder is assumed, so ask for one.
    private func firstRoot(for effective: Config) throws -> String {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
            throw ValidationError(
                "Nenhuma pasta para analisar. Use --root <pasta> ou preencha \"roots\" em ~/.faxina/config.json.")
        }
        print("Qual pasta de projetos analisar? (por exemplo, ~/codigo) ", terminator: "")
        fflush(stdout)
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
        guard !answer.isEmpty else { throw ValidationError("Nenhuma pasta informada.") }
        let root = try ConfigStore.absolutePath(answer)
        guard isDirectory(root) else { throw ValidationError("Não é uma pasta: \(printable(root))") }
        var checked = effective
        checked.roots = [root]
        try ConfigStore.validate(checked)

        // Only when there is no file of the user's yet: theirs is never rewritten.
        if config == nil, !FileManager.default.fileExists(atPath: ConfigStore.userURL.path) {
            print("Salvar como pasta padrão em ~/.faxina/config.json? [s/N] ", terminator: "")
            fflush(stdout)
            if (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "s" {
                try ConfigStore.createUserConfig(root: root)
            }
        }
        return root
    }

    private func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}
