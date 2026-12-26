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
        environment.archiveDisks = { unmounted.isOn ? [:] : ["1": [disk.path]] }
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

/// One at a time: each `Gate` holds one of the few threads that Swift tasks share, as many as
/// the processor has cores, and with all of them held no test goes on.
@MainActor @Suite(.serialized) struct ArchiveModelTests {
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

    /// Everything was written, and nothing was read back yet.
    private func stopHalfway(_ model: ArchiveModel, _ gate: Gate) async {
        await model.review()
        let copying = Task { await model.confirm() }
        while !gate.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
        model.stop()
        gate.open()
        await copying.value
    }

    @Test func stoppingBeforeWritingLeavesNothingToShow() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 2)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        let model = chosen(box, environment)
        await stopHalfway(model, gate)
        #expect(model.phase == .choosing && model.source != nil && !box.exists("hd/filme.copiando"))
        #expect(try environment.archives.load().isEmpty)
    }

    /// Stopped by the person, closed, and picked up from the list in another session.
    @Test func aStoppedCopyGoesOnFromTheList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 4)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        let first = chosen(box, environment)
        await stopHalfway(first, gate)
        guard case .stopped(let review, nil, let leftover) = first.phase else { return #expect(Bool(false), "\(first.phase)") }
        #expect(first.canResume(review, leftover) && box.exists("hd/filme.copiando"))

        let model = ArchiveModel(environment: environment)
        model.showList()
        let record = try #require(model.records.first)
        #expect(model.records.count == 1 && record.finishedAt == nil && record.name == "filme" && model.isConnected(record))
        // There is nothing to compare yet, nor an original to remove.
        await model.verify(record)
        #expect(model.phase == .list && model.errorMessage != nil)
        await model.askRemoval(record)
        #expect(model.phase == .list && model.errorMessage != nil)

        await model.resume(record)
        guard case .confirming(let again) = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(again.request.resuming == record.id)
        await model.confirm()
        guard case .copied = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(box.exists("hd/filme/cena.mov") && !box.exists("hd/filme.copiando"))
        #expect(model.records.count == 1 && model.records[0].finishedAt != nil && model.records[0].id == record.id)
    }

    @Test func anUnfinishedCopyInTheWayCanGoOn() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 4)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        let first = chosen(box, environment)
        await stopHalfway(first, gate)

        // The same choices, without going through the list.
        let model = chosen(box, environment)
        await model.review()
        #expect(model.phase == .choosing && model.unfinished != nil)
        await model.resumeUnfinished()
        guard case .confirming = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(model.unfinished == nil)
        // Right from the screen where it stopped, too.
        await first.resumeStopped()
        guard case .confirming = first.phase else { return #expect(Bool(false), "\(first.errorMessage ?? "")") }
    }

    @Test func verifiesAndRemovesLater() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let unmounted = Flag()
        let environment = try box.archive(unmounted: unmounted)
        let first = chosen(box, environment)
        await first.review()
        await first.confirm()

        let model = ArchiveModel(environment: environment)
        var gone: [String] = []
        model.onMoved = { gone.append($0) }
        model.showList()
        await model.verify(model.records[0])
        #expect(model.phase == .list && model.notice != nil && model.errorMessage == nil)

        // Without the disk nothing is said of the copy.
        unmounted.isOn = true
        await model.verify(model.records[0])
        #expect(model.errorMessage?.contains("Ligue o HD") == true && model.records[0].problem == nil)
        unmounted.isOn = false

        try box.file("hd/filme/roteiro.txt", "outro")
        await model.verify(model.records[0])
        #expect(model.records[0].problem != nil && model.errorMessage != nil && model.notice == nil)
        // Saying yes anyway changes nothing: the engine reads the disk again.
        await model.askRemoval(model.records[0])
        await model.confirmRemoval()
        #expect(model.phase == .list && gone.isEmpty && box.exists("home/Projetos/filme"))

        try FileManager.default.removeItem(at: box.url("hd/filme/roteiro.txt"))
        try FileManager.default.copyItem(at: box.url("home/Projetos/filme/roteiro.txt"), to: box.url("hd/filme/roteiro.txt"))
        await model.askRemoval(model.records[0])
        guard case .confirmingRemoval = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        model.cancel()
        #expect(model.phase == .list && box.exists("home/Projetos/filme"))
        await model.askRemoval(model.records[0])
        await model.confirmRemoval()
        guard case .removed = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(gone.count == 1 && !box.exists("home/Projetos/filme"))
        #expect(model.records[0].removedAt != nil && model.records[0].problem == nil)
    }

    /// Neither of them is the copy of this item that did not end.
    @Test func onlyOffersToGoOnWithTheSameItem() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 4)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        await stopHalfway(chosen(box, environment), gate)
        var record = try #require(try environment.archives.load().first)
        try box.file("home/Projetos/outro/filme/cena.mov")

        let other = chosen(box, environment)
        other.choose(source: box.url("home/Projetos/outro/filme"))
        await other.review()
        #expect(other.phase == .choosing && other.errorMessage != nil && other.unfinished == nil)
        record.finishedAt = Date()
        try environment.archives.save(record)
        let same = chosen(box, environment)
        await same.review()
        #expect(same.phase == .choosing && same.errorMessage != nil && same.unfinished == nil)
    }

    /// The app closed after the copy got its name, and before the list knew.
    @Test func aCopyThatEndedIsFoundOut() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let environment = try box.archive()
        let first = chosen(box, environment)
        await first.review()
        await first.confirm()
        var record = first.records[0]
        (record.finishedAt, record.manifestSHA256, record.checkedAt) = (nil, nil, nil)
        try environment.archives.save(record)

        let model = ArchiveModel(environment: environment)
        model.showList()
        await model.resume(model.records[0])
        #expect(model.phase == .list && model.notice != nil && model.errorMessage == nil)
        #expect(model.records[0].finishedAt != nil && model.records[0].manifestSHA256 == first.records[0].manifestSHA256)
    }

    @Test func aCopyThatWasMovedIsNotCalledBad() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let unmounted = Flag()
        let environment = try box.archive(unmounted: unmounted)
        let first = chosen(box, environment)
        await first.review()
        await first.confirm()
        try FileManager.default.moveItem(at: box.url("hd/filme"), to: box.url("hd/guardado"))
        unmounted.isOn = true
        let model = ArchiveModel(environment: environment)
        model.showList()
        unmounted.isOn = false
        await model.verify(model.records[0])
        #expect(model.phase == .list && model.errorMessage?.contains("movida") == true && model.records[0].problem == nil)
        // The disk was connected with the list already open.
        try FileManager.default.moveItem(at: box.url("hd/guardado"), to: box.url("hd/filme"))
        await model.askRemoval(model.records[0])
        guard case .confirmingRemoval = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
    }

    /// The disk went away and then the person asked to stop: what was written is there.
    @Test func stoppingWithoutTheDiskDoesNotForget() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 4)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        let model = chosen(box, environment)
        await model.review()
        let copying = Task { await model.confirm() }
        while !gate.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        try FileManager.default.moveItem(at: box.url("hd"), to: box.url("longe"))
        model.stop()
        gate.open()
        await copying.value
        guard case .stopped = model.phase else { return #expect(Bool(false), "\(model.phase)") }
        #expect(model.records.count == 1 && model.isStoppedInList && box.exists("longe/filme.copiando"))
    }

    @Test func givingUpGoesBackToTheList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = try box.archive()
        let gate = Gate(stopsAt: 4)
        environment.archiveVolume = { [read = environment.archiveVolume] in gate.pass(); return read($0) }
        await stopHalfway(chosen(box, environment), gate)
        let model = ArchiveModel(environment: environment)
        model.showList()
        await model.resume(model.records[0])
        guard case .confirming = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        model.cancel()
        #expect(model.phase == .list)
    }

    @Test func forgettingTouchesNothingElse() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let environment = try box.archive()
        let first = chosen(box, environment)
        await first.review()
        await first.confirm()
        let model = ArchiveModel(environment: environment)
        model.showList()
        model.forget(model.records[0])
        #expect(model.records.isEmpty)
        #expect(try environment.archives.load().isEmpty)
        #expect(box.exists("hd/filme/cena.mov") && box.exists("hd/filme.faxina.json") && box.exists("home/Projetos/filme"))
    }

    /// The copy is what matters: the list only says what went wrong with it.
    @Test func aBrokenListDoesNotStopTheCopy() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let environment = try box.archive()
        try box.file("home/.faxina/archives.json", "nada")
        let model = chosen(box, environment)
        await model.review()
        await model.confirm()
        guard case .copied = model.phase else { return #expect(Bool(false), "\(model.errorMessage ?? "")") }
        #expect(model.errorMessage?.contains("lista de arquivados") == true)
        #expect(try String(contentsOf: box.url("home/.faxina/archives.json"), encoding: .utf8) == "nada")
    }
}
