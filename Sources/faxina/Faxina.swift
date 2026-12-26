import ArgumentParser
import FaxinaCore
import Foundation

@main
struct Faxina: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "faxina",
        abstract: "Encontra pastas regeneráveis que ocupam disco. Só o apply mexe no disco, com confirmação.",
        subcommands: [ScanCommand.self, ShowCommand.self, ApplyCommand.self, LogCommand.self, ConfigCommand.self, MCPCommand.self]
    )
}
