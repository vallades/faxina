import FaxinaCore
import Foundation
import Observation

/// The same entries `faxina log` lists, newest first.
@MainActor @Observable
public final class HistoryModel {
    public private(set) var entries: [HistoryEntry] = []
    public var errorMessage: String?

    private let environment: AppEnvironment

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    public func load() {
        do {
            entries = HistoryStore.latestPerOperation(try environment.history.entries())
            errorMessage = nil
        } catch {
            entries = []
            errorMessage = message(for: error)
        }
    }
}
