import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct DuplicatesModelTests {
    /// Two copies of one video and two of an archive.
    private func model(_ box: Sandbox) throws -> DuplicatesModel {
        let text = String(repeating: "x", count: 100_000)
        for name in ["a.mov", "in/b.mov"] { try box.file("home/Docs/" + name, text) }
        for name in ["c.zip", "in/d.zip"] { try box.file("home/Docs/" + name, text + text) }
        return DuplicatesModel(environment: box.environment, scannedSize: 50_000)
    }

    private func group(_ model: DuplicatesModel, _ kind: FileKind) throws -> DuplicateGroup {
        try #require(model.result?.groups.first { $0.files[0].kind == kind })
    }

    @Test func nothingComesChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)

        await model.scan()

        #expect(model.errorMessage == nil)
        #expect(model.result?.groups.count == 2)
        #expect(model.selection.isEmpty)
        await model.review()
        #expect(model.phase == .results)
    }

    @Test func movesTheCopiesNotChosenToStayAndOnlyInChosenGroups() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        let videos = try group(model, .video)
        let suggested = model.keeper(of: videos)
        let other = try #require(videos.files.first { $0 != suggested })
        model.keep(other, in: videos)
        model.set(videos, selected: true)
        #expect(DuplicatesModel.fate(of: suggested, keeper: model.keeper(of: videos)) == .goes)
        #expect(DuplicatesModel.fate(of: other, keeper: model.keeper(of: videos)) == .stays)

        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("not asking: \(model.phase)")
            return
        }
        #expect(review.items == [suggested])
        #expect(review.keepers[suggested.path] == other)
        // Too late to change what is on screen.
        model.keep(suggested, in: videos)
        #expect(model.keeper(of: videos) == other)

        await model.confirm()

        guard case .done(_, let results, stoppedEarly: false) = model.phase,
            case .trashed = try #require(results.first).outcome, results.count == 1
        else {
            Issue.record("not done: \(model.phase)")
            return
        }
        let manager = FileManager.default
        #expect(!manager.fileExists(atPath: suggested.path) && manager.fileExists(atPath: other.path))
        #expect(box.exists("home/Docs/c.zip") && box.exists("home/Docs/in/d.zip"))
        model.backToResults()
        #expect(model.result?.groups.map { $0.files[0].kind } == [.archive])
        #expect(model.selection.isEmpty)
    }

    @Test func clonesOfTheOneThatStaysAlsoStay() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        try #require(clonefile(box.url("home/Docs/a.mov").path, box.url("home/Docs/clone.mov").path, 0) == 0)
        try #require(clonefile(box.url("home/Docs/c.zip").path, box.url("home/Docs/e.zip").path, 0) == 0)
        try FileManager.default.moveItem(at: box.url("home/Docs/in/d.zip"), to: box.url("aside.zip"))

        await model.scan()

        let videos = try group(model, .video)
        #expect(videos.files.map { DuplicatesModel.fate(of: $0, keeper: model.keeper(of: videos)) } == [.stays, .staysToo, .goes])
        #expect(model.freed(videos) == videos.files[2].size)
        // Copies that already share everything cannot be chosen.
        let archives = try group(model, .archive)
        model.set(archives, selected: true)
        #expect(model.selection.isEmpty)
    }

    @Test func checksOneFile() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)

        await model.scan(for: box.url("home/Docs/a.mov"))
        #expect(model.checkedFile == box.url("home/Docs/a.mov").path)
        #expect(model.result?.groups.count == 1)
        #expect(model.result?.groups.first?.files.count == 2)

        await model.scan(for: box.url("work"))
        #expect(model.phase == .idle)
        #expect(model.errorMessage != nil)
        #expect(model.checkedFile == nil)

        await model.scan()
        #expect(model.checkedFile == nil)
        #expect(model.result?.groups.count == 2)
    }

    @Test func aFileOutsideTheFoldersCanOnlyStay() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        try box.file("home/Desk/mine.mov", String(repeating: "x", count: 100_000))

        await model.scan(for: box.url("home/Desk/mine.mov"))

        let group = try #require(model.result?.groups.first)
        #expect(group.files.count == 3 && group.firstMustStay)
        model.keep(group.files[1], in: group)
        #expect(model.keeper(of: group).path == box.url("home/Desk/mine.mov").path)
        model.set(group, selected: true)
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("not asking: \(model.phase)")
            return
        }
        #expect(review.items.count == 2 && review.refused.isEmpty)
    }

    /// Together, two screens could move every copy.
    @Test func theOtherScreenWaitsAndThenWarns() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let content = String(repeating: "x", count: 60_000_000)
        for name in ["a.mov", "in/b.mov"] { try box.file("home/Docs/" + name, content) }
        @MainActor final class Holder {
            var state: AppState?
            var pressed: Task<Void, Never>?
        }
        let holder = Holder()
        var environment = box.environment
        let trash = environment.trash
        environment.trash = { url in
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    guard let state = holder.state, holder.pressed == nil else { return }
                    // The copy that stays, confirmed on the other screen meanwhile.
                    holder.pressed = Task { await state.files.confirm() }
                }
            }
            // Until the main actor got to it.
            while DispatchQueue.main.sync(execute: {
                MainActor.assumeIsolated { holder.state?.files.phase != .results }
            }) { usleep(1000) }
            return try trash(url)
        }
        let state = AppState(environment: environment)
        holder.state = state
        await state.duplicates.scan()
        await state.files.scan()
        let group = try #require(state.duplicates.result?.groups.first)
        let kept = state.duplicates.keeper(of: group)
        let file = try #require(state.files.result?.files.first { $0.path == kept.path })
        state.files.set(file, selected: true)
        await state.files.review()
        state.duplicates.set(group, selected: true)
        await state.duplicates.review()

        await state.duplicates.confirm()
        await holder.pressed?.value

        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(state.files.errorMessage == FileMoveModel.blockedMessage)
        // What went is no longer listed there, and the last copy is known as such.
        #expect(state.files.result?.files.map(\.path) == [kept.path])
        #expect(state.files.lastCopies == [kept.path])
        #expect(state.duplicates.result?.groups.isEmpty == true && state.duplicates.hasMoved)
    }

    @Test func aScreenThatIsMovingLocksTheSettings() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        _ = try model(box)
        @MainActor final class Holder {
            var state: AppState?
            var seen: [Bool] = []
        }
        let holder = Holder()
        var environment = box.environment
        let trash = environment.trash
        environment.trash = { url in
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    if let state = holder.state { holder.seen += [state.isActing, state.settings.isLocked()] }
                }
            }
            return try trash(url)
        }
        let state = AppState(environment: environment)
        holder.state = state
        // Below the 1 MB of the general search, but any size when checking one file.
        await state.duplicates.scan(for: box.url("home/Docs/a.mov"))
        state.duplicates.set(try #require(state.duplicates.result?.groups.first), selected: true)
        await state.duplicates.review()
        await state.duplicates.confirm()

        #expect(holder.seen == [true, true])
        #expect(!state.isActing && !state.settings.isLocked())
    }
}
