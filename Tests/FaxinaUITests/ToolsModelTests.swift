import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

extension Sandbox {
    /// Fake programs, that only touch the home folder of the test.
    fileprivate func tools() throws {
        let big = String(repeating: "x", count: 1_500_000)
        try file("home/.npm/_cacache/data", big)
        try file("home/Library/pnpm/store/v11/unused", big)
        for (name, question, answer, clean) in [
            ("npm", "config", "$HOME/.npm", "rm -rf \"${HOME:?}/.npm/_cacache\""),
            ("pnpm", "store path", "$HOME/Library/pnpm/store/v11", "rm -f \"${HOME:?}/Library/pnpm/store/v11/unused\""),
        ] {
            try file("bin/" + name, "#!/bin/sh\ncase \"$*\" in\n\"\(question)\"*) echo \"\(answer)\" ;;\n*) \(clean) ;;\nesac\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url("bin/" + name).path)
        }
    }
}

@MainActor @Suite struct ToolsModelTests {
    @Test func nothingComesChosenAndOnlyWhatWasConfirmedRuns() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.tools()
        let state = AppState(environment: box.environment)
        let model = state.tools
        await model.scan()
        #expect(model.errorMessage == nil && model.found?.items.map(\.tool) == [.npm, .pnpm])
        #expect(model.selectedItems.isEmpty)
        await model.review()
        #expect(model.phase == .results)

        model.set(try #require(model.found?.items.first), selected: true)
        #expect(ToolText.total(model.selectedItems) == "até 1,5 MB")
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase) \(model.errorMessage ?? "")")
            return
        }
        #expect(review.items.map(\.command) == [box.url("bin/npm").path + " cache clean --force"])
        #expect(box.exists("home/.npm/_cacache/data"))
        await model.confirm()
        guard case .done(_, let results, stoppedEarly: false) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(results.map(\.outcome) == [.cleaned])
        #expect(!box.exists("home/.npm/_cacache") && box.exists("home/Library/pnpm/store/v11/unused"))
    }

    @Test func protectingAFolderDuringTheQuestionCancels() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.tools()
        let model = ToolsModel(environment: box.environment)
        await model.scan()
        model.set(try #require(model.found?.items.first), selected: true)
        await model.review()
        box.protected.paths = [box.url("home/.npm").path]
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage?.contains("mudou") == true)
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(review.items.isEmpty && review.refused.count == 1)
        await model.confirm()
        #expect(box.exists("home/.npm/_cacache/data"))
    }

    @Test func waitsForTheOtherScreens() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.tools()
        let model = ToolsModel(environment: box.environment)
        await model.scan()
        model.set(try #require(model.found?.items.first), selected: true)
        await model.review()
        model.isBlocked = { true }
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage == FileMoveModel.blockedMessage)
        #expect(box.exists("home/.npm/_cacache/data"))
    }

    private func item(_ tool: Tool, size: Int64? = nil) -> ToolItem {
        ToolItem(
            tool: tool, program: "/x/" + tool.programName, arguments: tool.arguments, directory: "/h", folder: "/h/" + tool.rawValue,
            folderSize: 9, size: size, removals: [], identity: FileIdentity(device: 1, inode: 1, changeTime: .distantPast))
    }

    @Test func theTotalOnlyCountsWhatIsKnown() {
        let items = [item(.npm, size: 2_000_000), item(.pnpm), item(.uv)]
        #expect(ToolText.total(items) == "até 2,0 MB" && ToolText.total([items[1]]) == "Sem estimativa")
        #expect(ToolText.choice(items) == "Na escolha: 3 comandos. Quanto sai do pnpm e do uv, só depois de limpar.")
        #expect(ToolText.choice([items[0]]) == "Na escolha: 1 comando. Você vê cada um antes de confirmar.")
    }

    @Test func saysWhereGitLFSRan() {
        let text = ToolText.ran(item(.gitLFS))
        #expect(text.hasSuffix(" · na pasta /h") && DisplayText.printable(text) == text)
        #expect(ToolText.ran(item(.npm)) == "/x/npm cache clean --force")
    }

    @Test func doesNotSayThatThereIsNothingWhenSomethingWasLeftOut() {
        #expect(ToolText.nothing(ToolScanResult()).hasPrefix("Nenhuma das ferramentas"))
        #expect(ToolText.nothing(ToolScanResult(skipped: [Skipped(path: "/x", reason: "y")])).contains("Ignorados"))
    }

    @Test func saysWhatDidNotRun() {
        let review = ToolReview(items: [item(.npm), item(.pnpm), item(.uv)], refused: [Refusal(path: "/h/x", reason: "r")])
        let results = [
            ToolResult(item: review.items[0], outcome: .cleaned, freed: 5),
            ToolResult(item: review.items[1], outcome: .failed("Erro."), freed: 0),
        ]
        #expect(ToolsDoneView.pending(review, results).map(\.reason) == ["Erro.", "Não executado: a limpeza parou antes.", "r"])
    }
}
