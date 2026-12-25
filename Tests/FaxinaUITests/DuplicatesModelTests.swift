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
            // Until the main actor got to it, but not forever if it is not refused.
            for _ in 0..<5000 {
                let refused = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { holder.state?.files.phase == .results }
                }
                if refused { break }
                usleep(1000)
            }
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
        state.files.set(file, selected: true)
        await state.files.review()
        #expect(state.files.lastCopies == [kept.path])
        #expect(state.duplicates.result?.groups.isEmpty == true && state.duplicates.hasMoved)
    }

    /// A clone that stayed is still a copy: only the last one of them is the last.
    @Test func warnsOnlyWhenNoCopyWouldBeLeft() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let content = String(repeating: "x", count: 60_000_000)
        for name in ["a.mov", "b.mov"] { try box.file("home/Docs/" + name, content) }
        #expect(clonefile(box.url("home/Docs/a.mov").path, box.url("home/Docs/a2.mov").path, 0) == 0)
        let state = AppState(environment: box.environment)
        await state.duplicates.scan()
        await state.files.scan()
        let group = try #require(state.duplicates.result?.groups.first)
        let first = try #require(group.files.first { $0.path.hasSuffix("/a.mov") })
        state.duplicates.keep(first, in: group)
        state.duplicates.set(group, selected: true)
        await state.duplicates.review()
        #expect(state.duplicates.lastCopies.isEmpty)
        await state.duplicates.confirm()
        #expect(!box.exists("home/Docs/b.mov") && box.exists("home/Docs/a2.mov"))

        let files = try #require(state.files.result?.files)
        #expect(files.count == 2)
        for file in files { state.files.set(file, selected: true) }
        await state.files.review()
        #expect(state.files.lastCopies.count == 2)
        state.files.cancel()

        state.files.set(first, selected: true)
        for file in files where file.path != first.path { state.files.set(file, selected: false) }
        await state.files.review()
        #expect(state.files.lastCopies.isEmpty)
        await state.files.confirm()
        state.files.backToResults()

        let last = try #require(state.files.result?.files.first)
        state.files.set(last, selected: true)
        await state.files.review()
        #expect(state.files.lastCopies == [last.path])
    }

    /// No screen but Duplicates knows the groups, and the warning must not depend on it.
    @Test func warnsWhenTheCopiesLeaveOneByOneThroughTheList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let content = String(repeating: "x", count: 60_000_000)
        for name in ["a.mov", "b.mov", "c.mov"] { try box.file("home/Docs/" + name, content) }
        let state = AppState(environment: box.environment)
        await state.duplicates.scan()
        await state.files.scan()
        func ask(_ name: String) async throws {
            let file = try #require(state.files.result?.files.first { $0.path.hasSuffix(name) })
            state.files.set(file, selected: true)
            await state.files.review()
        }

        try await ask("a.mov")
        #expect(state.files.lastCopies.isEmpty)
        await state.files.confirm()
        state.files.backToResults()

        // Same path, other content: no longer a copy.
        try box.file("home/Docs/c.mov", String(repeating: "y", count: 60_000_000))
        try await ask("b.mov")
        #expect(state.files.lastCopies == [box.url("home/Docs/b.mov").path])
        state.files.cancel()

        // A copy found later counts.
        try box.file("home/Docs/d.mov", content)
        await state.duplicates.scan()
        await state.files.review()
        #expect(state.files.lastCopies.isEmpty)
    }

    @Test func anotherScreenOnlyDropsTheChoicesItTouched() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        let group = try #require(model.result?.groups.first)
        model.set(group, selected: true)

        model.note(gone: ["/elsewhere/other.mov"])
        #expect(model.selectedGroups.count == 1 && !model.hasMoved)

        await model.review()
        model.note(gone: ["/elsewhere/other.mov"])
        guard case .confirming = model.phase else { Issue.record("still asking"); return }
        model.note(gone: [group.files[0].path])
        #expect(model.phase == .results && model.errorMessage != nil)
        #expect(model.selectedGroups.isEmpty && model.hasMoved)
    }

    /// The search had already seen the file when another screen moved it.
    @Test func whatLeftDuringTheSearchIsNotListed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = LargeFilesModel(environment: box.environment, scannedSize: 1)
        try box.file("home/Docs/a.mov")
        try box.file("home/Docs/b.mov")
        let gone = box.url("home/Docs/a.mov").path

        let search = Task { await model.scan() }
        try await eventually { model.phase != .idle }
        model.note(gone: [gone])
        await search.value

        #expect(model.result?.files.map(\.path) == [box.url("home/Docs/b.mov").path])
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

@MainActor @Suite struct KnownCopiesTests {
    private func file(_ path: String, inode: UInt64, length: Int64 = 10, used: Date? = nil) -> FoundFile {
        FoundFile(
            path: path, size: 10, length: length, modified: Date(timeIntervalSince1970: 0), lastUsed: used,
            kind: .other, device: 1, inode: inode, sharesSpace: false)
    }

    /// It runs while the window waits.
    @Test func thousandsOfGroupsAreQuick() {
        let groups = (0..<5000).map { number in
            DuplicateGroup((0..<3).map { file("/\(number)/\($0)", inode: UInt64(number * 3 + $0 + 1)) })
        }
        let known = KnownCopies()
        let elapsed = ContinuousClock().measure {
            known.found(groups)
            known.found(groups)
        }
        // Comparing every pair of groups took more than a minute.
        #expect(elapsed < .seconds(5))
    }

    @Test func openingAFileDoesNotSplitItsGroup() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        for name in ["a", "b", "d"] { try box.file("home/Docs/" + name) }
        func found(_ name: String, used: Date? = nil) throws -> FoundFile {
            let path = box.url("home/Docs/" + name).path
            var info = stat()
            try #require(lstat(path, &info) == 0)
            return FoundFile(
                path: path, size: 1, length: info.st_size, modified: FileScanner.date(info.st_mtimespec),
                lastUsed: used, kind: .other, device: UInt64(info.st_dev), inode: info.st_ino, sharesSpace: false)
        }
        let known = KnownCopies()
        known.found([DuplicateGroup([try found("a"), try found("b")])])
        known.found([DuplicateGroup([try found("a", used: Date()), try found("d")])])

        #expect(known.last(in: FileReview(items: [try found("b")], refused: [])).isEmpty)
        let all = try ["a", "b", "d"].map { try found($0) }
        #expect(known.last(in: FileReview(items: all, refused: [])) == all.map(\.path))
    }
}
