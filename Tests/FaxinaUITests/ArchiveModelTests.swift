import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

extension Sandbox {
    /// A folder that poses as the external disk.
    fileprivate func archive(unmounted: Flag = Flag(), protecting: Flag = Flag()) throws -> AppEnvironment {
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
        environment.archiveVolume = { _ in unmounted.isOn ? nil : disk }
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
