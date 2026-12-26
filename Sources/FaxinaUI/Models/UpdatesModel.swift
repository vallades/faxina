import FaxinaCore
import Foundation
import Observation

/// Looks for new versions, only when the person asks. It downloads and installs nothing,
/// and keeps nothing after Faxina closes.
@MainActor @Observable
public final class UpdatesModel {
    enum Phase: Equatable {
        case idle, searching
        case results(at: Date)
    }

    private(set) var phase = Phase.idle
    /// Who will be asked, to show before asking.
    private(set) var preview: UpdateChecker.Preview?
    private(set) var items: [UpdateItem] = []
    private(set) var progress = ""
    var errorMessage: String?
    /// There is someone else to ask since the last time the person saw the list.
    private(set) var hasNews = false

    private let environment: AppEnvironment
    private var searching: Task<[UpdateItem], any Error>?
    private var generation = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    private func checker() throws -> UpdateChecker {
        UpdateChecker(
            config: try environment.scanConfig(), home: environment.home,
            applications: [environment.applications, environment.home.appendingPathComponent("Applications", isDirectory: true)],
            caskrooms: environment.caskrooms, toolFolders: environment.toolFolders, fetcher: environment.updates)
    }

    /// Reads only what is in this Mac.
    func readPreview() async {
        guard phase == .idle else { return }
        do {
            let checker = try checker()
            let read = await Task.detached { checker.preview() }.value
            if phase == .idle { preview = read }
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// The only path to the network, from the button on screen. It asks only who the screen
    /// said that would be asked: with something new, it shows again and waits.
    func search() async {
        guard phase != .searching, let shown = preview else { return }
        generation += 1
        let run = generation
        let before = phase
        phase = .searching
        progress = ""
        errorMessage = nil
        hasNews = false
        do {
            let checker = try checker()
            // One that was cancelled may still be ending.
            _ = await searching?.result
            let now = await Task.detached { checker.preview() }.value
            guard run == generation else { return }
            preview = now
            guard now.fits(in: shown) else {
                phase = .idle
                hasNews = true
                return
            }
            let report = reporter(run)
            let task = Task.detached { try await checker.check(now, progress: report) }
            searching = task
            let found = try await task.value
            guard run == generation else { return }
            items = found.sorted { Self.order($0, $1) }
            phase = .results(at: Date())
        } catch {
            guard run == generation else { return }
            phase = before
            errorMessage = message(for: error)
        }
    }

    private func reporter(_ run: Int) -> @Sendable (String) -> Void {
        { [weak self] text in
            Task { @MainActor in
                guard let self, run == self.generation else { return }
                self.progress = DisplayText.printable(text)
            }
        }
    }

    func cancel() {
        guard phase == .searching else { return }
        generation += 1
        searching?.cancel()
        phase = .idle
    }

    func reset() {
        cancel()
        generation += 1
        phase = .idle
        items = []
        preview = nil
    }

    /// Something new first, and what nobody knows about last.
    private static func order(_ a: UpdateItem, _ b: UpdateItem) -> Bool {
        rank(a) != rank(b) ? rank(a) < rank(b) : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    private static func rank(_ item: UpdateItem) -> Int {
        switch item.status {
        case .outdated: 0
        case .needsSystem: 1
        case .unknown: 2
        case .current, .notListed: 3
        }
    }

    var outdated: [UpdateItem] { items.filter { if case .outdated = $0.status { true } else { false } } }
    /// With a way to know, and still no answer.
    var unanswered: Int {
        items.count { if case .unknown = $0.status { $0.source != .none } else { false } }
    }
    var command: String? { UpdateChecker.command(items) }
}
