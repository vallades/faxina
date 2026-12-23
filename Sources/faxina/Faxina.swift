import ArgumentParser
import FaxinaCore
import Foundation

@main
struct Faxina: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "faxina",
        abstract: "Encontra pastas regeneráveis que ocupam disco. Nesta fase, só lê: nada é apagado.",
        subcommands: [ScanCommand.self, ShowCommand.self, ConfigCommand.self]
    )
}
