import ArgumentParser
import FaxinaCore
import Foundation

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Mostra a configuração efetiva."
    )

    @Option(name: .long, help: "Arquivo de configuração a usar.")
    var config: String?

    func run() throws {
        let url = configURL(config)
        let effective = try ConfigStore.load(from: url)
        let source = try ConfigStore.effectiveURL(from: url)
        // The origin goes to stderr so that stdout is pure JSON.
        printError(
            source == ConfigStore.bundledURL
                ? "Origem: padrões embutidos no programa"
                : "Origem: \(printable(source.path))")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(effective), as: UTF8.self))
    }
}
