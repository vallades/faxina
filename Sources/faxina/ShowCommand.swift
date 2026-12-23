import ArgumentParser
import FaxinaCore

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Mostra um plano salvo."
    )

    @Argument(help: "Id ou caminho do plano. Sem isso, o mais recente.")
    var plan: String?

    @Option(name: .long, parsing: .unconditional, help: "Mostra só os <limit> maiores itens.")
    var limit: Int?

    @Flag(name: .long, help: "Lista também o que foi ignorado e por quê.")
    var skipped = false

    func validate() throws {
        if let limit, limit < 1 {
            throw ValidationError("--limit precisa ser pelo menos 1.")
        }
    }

    func run() throws {
        let loaded = try PlanStore().load(plan)
        print(Report.details(of: loaded, limit: limit, includeSkipped: skipped))
    }
}
