import FaxinaCore
import Foundation
import Observation

/// Whether assistants may ask Faxina for plans, and how to tell one where Faxina is.
@MainActor @Observable
public final class AssistantsModel {
    public private(set) var isOn = false
    public var errorMessage: String?
    /// Ready for a terminal. `nil` when this copy of the app came without the command line.
    let command: String?

    private let store: AssistantStore
    private var lastProblem: String?

    public init(environment: AppEnvironment) {
        store = environment.assistants
        command = environment.commandLine().map { "claude mcp add --scope user faxina -- \(Self.quoted($0.path)) mcp" }
    }

    /// The command line may have changed it. A problem is told once, until it is another.
    func load() {
        do {
            isOn = try store.isEnabled()
            if errorMessage == lastProblem { errorMessage = nil }
            lastProblem = nil
        } catch {
            isOn = false
            let text = message(for: error)
            if text != lastProblem { errorMessage = text }
            lastProblem = text
        }
    }

    func setOn(_ on: Bool) {
        do {
            try store.setEnabled(on)
            errorMessage = nil
            isOn = on
        } catch {
            load()
            errorMessage = message(for: error)
        }
    }

    /// As one word of a shell, whatever is in it.
    static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
    }
}
