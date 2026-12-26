import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

extension Sandbox {
    /// A folder that poses as the external disk.
    /// `gate` stops whoever asks about the disk.
    fileprivate func archive(unmounted: Flag = Flag(), protecting: Flag = Flag(), gate: Gate? = nil) throws -> AppEnvironment {
        try file("home/Projetos/filme/cena.mov", String(repeating: "a", count: 3_000_000))
        try file("home/Projetos/filme/roteiro.txt")
        try FileManager.default.createDirectory(at: url("hd"), withIntermediateDirectories: true)
        let disk = ArchiveVolume(
            path: url("hd").path, name: "HD", format: "apfs", uuid: "1", device: 999_999, blockSize: 4096,
            free: 1_000_000_000_000)
        var environment = environment
        let config = try environment.applyConfig()
        let home = url("home/Projetos").path
        environment.applyConfig = {
            var config = config
            if protecting.isOn { config.protectedPaths = [home] }
            return config
        }
        environment.archiveVolume = { _ in
            gate?.pass()
            return unmounted.isOn ? nil : disk
        }
        return environment
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Holds one passage until told to go on, so that a test acts at a known moment.
private final class Gate: @unchecked Sendable {
    private let stopsAt: Int
    private let lock = NSLock()
    private let opened = DispatchSemaphore(value: 0)
    private var count = 0
    var isWaiting: Bool { lock.withLock { count >= stopsAt } }

    init(stopsAt: Int) { self.stopsAt = stopsAt }

    func pass() {
        let stops = lock.withLock {
            count += 1
            return count == stopsAt
        }
        if stops { opened.wait() }
    }

    func open() { opened.signal() }
}

@MainActor @Suite struct ArchiveModelTests {
    private func chosen(_ box: Sandbox, _ environment: AppEnvironment) -> ArchiveModel {
        let model = ArchiveModel(environment: environment)
        model.choose(source: box.url("home/Projetos/filme"))
        model.choose(folder: box.url("hd"))
        return model
    }

    @Test func theOriginalTakesTwoConfirmations() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = chosen(box, try box.archive())
        var gone: [String] = []
        model.onMoved = { gone.append($0) }
        #expect(model.name == "filme" && model.canReview)

        await model.review()
        guard case .confirming(let review) = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(review.files == 2 && !box.exists("hd/filme"))
        // Neither of these answers this question.
        await model.confirmRemoval()
        model.askRemoval()
        #expect(model.phase == .confirming(review))

        await model.confirm()
        guard case .copied(let copy) = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(box.exists("hd/filme/cena.mov") && box.exists("hd/filme.faxina.json"))
        #expect(box.exists("home/Projetos/filme/cena.mov") && gone.isEmpty)
        await model.confirmRemoval()
        #expect(model.phase == .copied(copy) && box.exists("home/Projetos/filme"))

        model.askRemoval()
        #expect(model.phase == .confirmingRemoval(copy) && box.exists("home/Projetos/filme"))
        model.cancel()
        #expect(model.phase == .copied(copy))
        model.askRemoval()
        await model.confirmRemoval()
        guard case .removed = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(!box.exists("home/Projetos/filme") && box.exists("hd/filme/cena.mov"))
        #expect(gone == [box.url("home/Projetos/filme").path])

        model.startOver()
        #expect(model.phase == .choosing && model.source == nil && model.name.isEmpty && model.folder != nil)
    }

    @Test func theNameFollowsUntilThePersonWritesOne() throws {
        let model = ArchiveModel(environment: try Sandbox().environment)
        model.choose(source: URL(fileURLWithPath: "/a/um"))
        model.choose(source: URL(fileURLWithPath: "/a/dois"))
        #expect(model.name == "dois" && !model.canReview)
        model.name = "Final"
        model.choose(source: URL(fileURLWithPath: "/a/tres"))
        #expect(model.name == "Final")
    }

    @Test func aProtectedFolderLeadsToTheSettings() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let protecting = Flag()
        let model = chosen(box, try box.archive(protecting: protecting))
        protecting.isOn = true
        await model.review()
        #expect(model.phase == .choosing && model.needsSettings && model.errorMessage != nil)
        protecting.isOn = false
        await model.review()
        #expect(!model.needsSettings)
        // Protected with the question on screen.
        protecting.isOn = true
        await model.confirm()
        #expect(model.phase == .choosing && model.needsSettings && !box.exists("hd/filme"))
    }

    @Test func withoutTheDiskTheOriginalStays() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let unmounted = Flag()
        let model = chosen(box, try box.archive(unmounted: unmounted))
        await model.review()
        await model.confirm()
        model.askRemoval()
        unmounted.isOn = true
        await model.confirmRemoval()
        guard case .copied = model.phase else { return #expect(Bool(false)) }
        #expect(model.errorMessage?.contains("não está ligado") == true && box.exists("home/Projetos/filme"))
    }

    @Test func waitsForAnotherScreen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = chosen(box, try box.archive())
        await model.review()
        await model.confirm()
        model.askRemoval()
        model.isBlocked = { true }
        await model.confirmRemoval()
        #expect(model.errorMessage == FileMoveModel.blockedMessage && box.exists("home/Projetos/filme"))
    }

    /// The disk is asked about while checking, again before writing, when it is opened and
    /// after everything was written.
    @Test(arguments: [(2, false), (4, true)]) func stoppingShowsOnlyWhatIsThere(moment: Int, isThere: Bool) async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let gate = Gate(stopsAt: moment)
        let model = chosen(box, try box.archive(gate: gate))
        await model.review()
        guard case .confirming(let review) = model.phase else { return #expect(Bool(false)) }
        let copying = Task { await model.confirm() }
        while !gate.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        model.stop()
        gate.open()
        await copying.value
        #expect(model.phase == (isThere ? .stopped(review, reason: nil, leftover: review.workFolder) : .choosing))
        #expect(box.exists("hd/filme.copiando") == isThere && !box.exists("hd/filme"))
        #expect(box.exists("home/Projetos/filme/cena.mov") && model.errorMessage == nil)
    }

    /// It is not where it was, so the screen cannot say that it is.
    @Test func aDoubtfulMoveSaysToLookInTheTrash() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let (throwAway, other) = (environment.trash, box.url("hd"))
        environment.trash = { url in
            _ = try throwAway(url)
            return other
        }
        let model = chosen(box, environment)
        var gone = 0
        model.onMoved = { _ in gone += 1 }
        await model.review()
        await model.confirm()
        model.askRemoval()
        await model.confirmRemoval()
        guard case .removed(_, let removal) = model.phase else { return #expect(Bool(false)) }
        #expect(removal.doubt != nil && gone == 1 && model.errorMessage?.contains("saiu do lugar") == true)
    }

    @Test func aRepeatedNameGoesBackToTheChoice() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = chosen(box, try box.archive())
        try box.file("hd/filme/outro.txt")
        await model.review()
        #expect(model.phase == .choosing && model.errorMessage?.contains("Já existe") == true && !model.needsSettings)
        model.name = "filme 2"
        await model.review()
        await model.confirm()
        #expect(box.exists("hd/filme 2/cena.mov") && box.exists("hd/filme/outro.txt"))
    }

    @Test func aChangeOfSettingsDropsTheQuestionsAndKeepsTheCopy() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = chosen(box, try box.archive())
        await model.review()
        model.reset()
        #expect(model.phase == .choosing && model.source != nil)
        await model.review()
        await model.confirm()
        guard case .copied(let copy) = model.phase else { return #expect(Bool(false)) }
        model.askRemoval()
        model.reset()
        #expect(model.phase == .copied(copy))
    }

    @Test func placesAreShownFromTheNameOfTheDisk() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = chosen(box, try box.archive())
        await model.review()
        guard case .confirming(let review) = model.phase else { return #expect(Bool(false)) }
        #expect(ArchiveText.place(review) == "HD/filme")
        #expect(ArchiveText.warnings(review).isEmpty)
    }
}
