import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    func add() { lock.withLock { stored += 1 } }
    var value: Int { lock.withLock { stored } }
}

@MainActor @Suite struct UpdatesModelTests {
    private func fill(_ box: Sandbox) throws {
        for (name, version) in [("Atual", "2"), ("Velho", "1")] {
            try box.file(
                "Applications/\(name).app/Contents/Info.plist",
                "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>org.example.\(name.lowercased())</string><key>CFBundleVersion</key>"
                    + "<string>\(version)</string><key>SUFeedURL</key><string>https://example.com/x</string></dict></plist>")
        }
    }

    @Test func onlyAsksWhenThePersonDoes() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fill(box)
        let asked = Count()
        var environment = box.environment
        environment.updates = UpdateFetcher { _ in
            asked.add()
            return Data("<rss><channel><item><sparkle:version>2</sparkle:version></item></channel></rss>".utf8)
        }
        let state = AppState(environment: environment)
        state.section = .updates
        // Not before the screen says who is asked.
        await state.updates.search()
        #expect(asked.value == 0 && state.updates.phase == .idle)
        await state.updates.readPreview()
        await state.goAround()
        #expect(asked.value == 0 && state.updates.preview?.hosts == ["example.com"] && state.updates.phase == .idle)
        await state.updates.search()
        #expect(asked.value == 2 && state.updates.outdated.map(\.name) == ["Velho"] && state.updates.items.first?.name == "Velho")
        #expect(state.updates.command == nil)
        #expect(!FileManager.default.fileExists(atPath: box.url("history.jsonl").path))
        state.updates.reset()
        #expect(state.updates.items.isEmpty && state.updates.phase == .idle && asked.value == 2)
    }

    @Test func someoneNewIsShownBeforeBeingAsked() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fill(box)
        let asked = Count()
        var environment = box.environment
        environment.updates = UpdateFetcher { _ in
            asked.add()
            return Data()
        }
        let model = UpdatesModel(environment: environment)
        await model.readPreview()
        await model.search()
        #expect(asked.value == 2 && model.unanswered == 2)
        try box.file(
            "Applications/Outro.app/Contents/Info.plist",
            "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>org.example.outro</string>"
                + "<key>CFBundleVersion</key><string>1</string><key>SUFeedURL</key><string>https://outro.example.com/x</string></dict></plist>")
        await model.search()
        #expect(asked.value == 2 && model.phase == .idle && model.hasNews && model.preview?.hosts == ["example.com", "outro.example.com"])
        await model.search()
        #expect(asked.value == 5 && !model.hasNews)
    }

    @Test func cancelForgetsTheAnswer() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fill(box)
        var environment = box.environment
        environment.updates = UpdateFetcher { _ in
            try await Task.sleep(for: .seconds(30))
            return Data()
        }
        let model = UpdatesModel(environment: environment)
        await model.readPreview()
        let search = Task { await model.search() }
        while model.phase != .searching { await Task.yield() }
        model.cancel()
        await search.value
        #expect(model.phase == .idle && model.items.isEmpty && model.errorMessage == nil)
    }
}
