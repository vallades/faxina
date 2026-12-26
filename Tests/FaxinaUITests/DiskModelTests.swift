import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct DiskModelTests {
    private func text(_ megabytes: Int) -> String { String(repeating: "x", count: megabytes * 1_000_000) }

    @Test func measuresOnlyWhenAsked() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Movies/a.mov", text(3))
        let state = AppState(environment: box.environment)
        #expect(state.disk.phase == .idle)

        await state.disk.readSpace()
        #expect(state.disk.space?.free == 40_000_000 && state.disk.phase == .idle)

        await state.disk.scan()
        let usage = try #require(state.disk.usage)
        #expect(usage.categories[.videos] ?? 0 >= 3_000_000)
        #expect(box.exists("home/Movies/a.mov"))

        // A folder protected in the settings must not stay on screen.
        state.settings.onChange?()
        #expect(state.disk.phase == .idle)
    }

    @Test func goesIntoFoldersAndBack() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Docs/trip/a.mov", text(3))
        try box.file("home/Docs/trip/more/b.mov", text(2))
        try box.file("home/Tool.app/Contents/x", text(4))
        let model = AppState(environment: box.environment).disk
        await model.scan()
        let usage = try #require(model.usage)
        func index(_ name: String) throws -> Int { try #require(usage.folders.firstIndex { $0.name == name }) }

        // Not a child of what is on screen.
        model.enter(try index("trip"))
        #expect(model.trail == [0])
        // The Finder shows it as one file.
        model.enter(try index("Tool.app"))
        #expect(model.trail == [0])

        model.enter(try index("Docs"))
        model.enter(try index("trip"))
        #expect(model.current?.name == "trip")
        // Only files inside.
        model.enter(try index("more"))
        #expect(model.trail.count == 3)

        model.goBack(to: 1)
        #expect(model.current?.name == "Docs")
        model.goBack(to: 7)
        #expect(model.trail.count == 2)
        await model.scan()
        #expect(model.trail == [0])
    }

    @Test func givingUpLeavesNothingBehind() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov")
        let model = AppState(environment: box.environment).disk
        let run = Task { await model.scan() }
        try await eventually { model.phase != .idle }
        model.reset()
        await run.value
        #expect(model.phase == .idle && model.errorMessage == nil)
    }

    @Test func aProtectedHomeIsExplained() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov")
        var environment = box.environment
        let home = environment.home.path
        environment.scanConfig = { Config(roots: [], protectedPaths: [home], idleDays: 0, rules: []) }
        let model = AppState(environment: environment).disk
        await model.scan()
        #expect(model.phase == .idle && model.errorMessage?.contains("protegida") == true)
    }

    /// Free space read later must not be mixed with older sizes.
    @Test func resultsKeepTheSpaceOfWhenTheyWereMeasured() async throws {
        final class Free: @unchecked Sendable { var bytes: Int64 = 40_000_000 }
        let free = Free()
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov")
        var environment = box.environment
        environment.space = { DiskSpace(total: 100_000_000, free: free.bytes) }
        let state = AppState(environment: environment)
        await state.disk.scan()
        #expect(!state.disk.isOutdated)

        free.bytes = 70_000_000
        await state.disk.readSpace()
        state.files.onMoved(["/x"])

        #expect(state.disk.space?.free == 70_000_000 && state.disk.isOutdated)
        guard case .results(_, let space, let date) = state.disk.phase else {
            Issue.record("no results")
            return
        }
        #expect(space?.free == 40_000_000)
        #expect(DiskText.when(date, outdated: true).hasSuffix("antes da última remoção."))
        await state.disk.scan()
        #expect(!state.disk.isOutdated)
    }

    @Test func aCleanupMakesTheMeasureOld() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let state = AppState(environment: box.environment)
        state.cleanup.onCleaned()
        #expect(state.disk.isOutdated)
    }

    // MARK: - Blocks

    private func usage(_ children: [(String, Int64, DiskUsage.Status)], files: Int64 = 0, smaller: Int64 = 0)
        -> DiskUsage
    {
        func folder(_ name: String, _ size: Int64, _ status: DiskUsage.Status = .read) -> DiskUsage.Folder {
            DiskUsage.Folder(
                path: "/h/" + name, name: name, size: size, files: size, smaller: 0, children: [], isPackage: false,
                status: status)
        }
        var home = folder("h", children.reduce(files + smaller) { $0 + $1.1 })
        home.files = files
        home.smaller = smaller
        home.children = Array(1..<(children.count + 1))
        return DiskUsage(
            folders: [home] + children.map { folder($0.0, $0.1, $0.2) }, categories: [:], unreadable: 0, limited: false)
    }

    @Test func blocksAddUpToWhatIsInUse() {
        let found = usage(
            [("Movies", 50, .read), ("Documents", 20, .read), ("Library", 0, .needsAccess)], files: 5, smaller: 1)
        let blocks = DiskBlock.all(of: 0, in: found, space: DiskSpace(total: 200, free: 90))

        #expect(blocks.map(\.title)
            == ["Filmes", "macOS e não medido", "Documentos", "Arquivos soltos", "Pastas pequenas", "Biblioteca"])
        #expect(blocks.reduce(0) { $0 + $1.size } == 110)
        #expect(DiskBlock.drawn(blocks).count == 5)
        // Inside a folder there is no rest of the disk, and names stay as they are.
        #expect(DiskBlock.all(of: 1, in: found, space: DiskSpace(total: 200, free: 90)).map(\.title) == ["Arquivos soltos"])
        #expect(!DiskBlock.all(of: 0, in: found, space: nil).contains { $0.kind == .rest })
    }

    @Test func theSmallestAreDrawnTogether() {
        let found = usage((1...40).map { ("f\($0)", Int64($0), .read) }, smaller: 30)
        let blocks = DiskBlock.all(of: 0, in: found, space: nil)
        let drawn = DiskBlock.drawn(blocks)

        #expect(drawn.count == DiskBlock.limit && Set(drawn.map(\.id)).count == drawn.count)
        #expect(drawn.map(\.size) == drawn.map(\.size).sorted(by: >))
        #expect(drawn.reduce(0) { $0 + $1.size } == blocks.reduce(0) { $0 + $1.size })
    }

    @Test func categoriesEndWithWhatWasNotMeasured() {
        var found = usage([("a", 60, .read)])
        found.categories = [.other: 10, .videos: 30, .projects: 20]
        let shares = CategoryShare.all(found, space: DiskSpace(total: 100, free: 30))
        #expect(shares.map(\.size) == [30, 20, 10, 10])
        #expect(shares.last?.title == "macOS e não medido")
    }

    @Test func warnsOnlyWhenLittleIsFree() {
        #expect(HomeText.headline(DiskSpace(total: 100, free: 9)) == "Seu disco está quase cheio")
        #expect(HomeText.headline(DiskSpace(total: 100, free: 10)) == "Espaço livre")
    }

    @Test(arguments: [
        [1.0], [6, 6, 4, 3, 2, 2, 1], [1_000_000, 1], Array(repeating: 1.0, count: 16),
    ])
    func rectanglesFillTheMapWithoutOverlapping(_ sizes: [Double]) {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let rects = Treemap.layout(sizes, in: bounds)
        let total = sizes.reduce(0, +)

        #expect(rects.count == sizes.count)
        for (size, rect) in zip(sizes, rects) {
            #expect(abs(rect.width * rect.height - 240_000 * size / total) < 1)
            #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect))
        }
        for (index, rect) in rects.enumerated() {
            for other in rects.dropFirst(index + 1) {
                let both = rect.intersection(other)
                #expect(both.isNull || both.width * both.height < 1)
            }
        }
    }

    @Test func aMapWithoutSpaceDrawsNothing() {
        #expect(Treemap.layout([1, 2], in: .zero) == [.zero, .zero])
        #expect(Treemap.layout([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
    }

    @Test func withNobodyLookingTheSpaceIsReadNowAndThen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let count = Count()
        var environment = box.environment
        environment.space = {
            count.add()
            return DiskSpace(total: 100, free: 50)
        }
        let model = DiskModel(environment: environment)
        await model.refreshSpace()
        await model.refreshSpace(now: Date() + 120)
        #expect(count.value == 1)
        await model.refreshSpace(now: Date() + 300)
        #expect(count.value == 2)
        // A clock that went back, and something removed.
        await model.refreshSpace(now: Date() - 3600)
        #expect(count.value == 3)
        model.noteRemoval()
        await model.refreshSpace()
        #expect(count.value == 4)
        // A screen always asks.
        await model.readSpace()
        #expect(count.value == 5)
    }

    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int { lock.withLock { _value } }
        func add() { lock.withLock { _value += 1 } }
    }
}
