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

        let url = try PlanStore().save(plan)
        print(Report.summary(of: plan, savedAt: url))
    }

    private func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}
