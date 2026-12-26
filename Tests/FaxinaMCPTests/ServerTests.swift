import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaMCP

private final class Outbox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [JSON] = []
    private var broken = 0

    func add(_ data: Data) {
        lock.withLock {
            if data.contains(UInt8(ascii: "\n")) { broken += 1 }
            messages.append(JSON(data) ?? .null)
        }
    }
    var all: [JSON] { lock.withLock { messages } }
    var isClean: Bool { lock.withLock { broken == 0 && !messages.contains(.null) } }
    func answer(_ id: JSON) -> JSON? { all.first { $0["id"] == id } }
}

private let modernMeta: JSON = [
    "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:],
]

private struct Conversation {
    let box: Sandbox
    let outbox = Outbox()
    let server: Server

    init(_ box: Sandbox, tools: Toolbox? = nil, mostCalls: Int = 8) {
        self.box = box
        let outbox = outbox
        server = Server(tools: tools ?? box.tools, version: "9.9", mostCalls: mostCalls) { outbox.add($0) }
    }

    func send(_ message: JSON) { server.receive(message.data) }

    func ask(_ id: JSON, _ method: String, _ params: JSON = [:], modern: Bool = true, token: JSON? = nil) {
        var fields = params.fields!
        var meta = modern ? modernMeta.fields! : [:]
        meta["progressToken"] = token
        if !meta.isEmpty { fields["_meta"] = .object(meta) }
        send(["jsonrpc": "2.0", "id": id, "method": .string(method), "params": .object(fields)])
    }

    func answer(_ id: JSON) async throws -> JSON {
        let limit = ContinuousClock.now + .seconds(30)
        while true {
            if let found = outbox.answer(id) { return found }
            try #require(ContinuousClock.now < limit, "no answer")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// One at a time: some of them hold the threads that Swift gives to tasks, which are few.
@Suite(.serialized) struct ServerTests {
    @Test func theCurrentRevision() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let talk = Conversation(box)
        talk.ask("d", "server/discover")
        let found = try await talk.answer("d")["result"]!
        #expect(found["resultType"] == "complete")
        #expect(found["supportedVersions"] == ["2026-07-28"])
        #expect(found["capabilities"] == ["tools": [:]])
        #expect(found["ttlMs"]?.number != nil)
        #expect(found["cacheScope"] == "public")
        #expect(found["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "faxina")

        talk.ask(2, "tools/list")
        let list = try await talk.answer(2)["result"]!
        #expect(list["resultType"] == "complete")
        #expect(list["ttlMs"]?.number != nil)
        #expect(list["tools"]?.items.compactMap { $0["name"]?.text } == Toolbox.Tool.allCases.map(\.rawValue))
        for tool in list["tools"]!.items {
            #expect(tool["inputSchema"]?["type"] == "object")
            #expect(tool["annotations"]?["destructiveHint"] == false)
        }

        talk.ask(3, "tools/call", ["name": "espaco_em_disco"])
        let space = try await talk.answer(3)["result"]!
        #expect(space["resultType"] == "complete")
        #expect(space["isError"] == false)
        let text = try #require(space["content"]?.items.first?["text"]?.text)
        #expect(JSON(Data(text.utf8))?["livre_bytes"] == 40_000_000_000)

        // Gone from this revision.
        talk.ask(4, "ping")
        #expect(try await talk.answer(4)["error"]?["code"] == -32601)
        talk.ask(5, "initialize")
        #expect(try await talk.answer(5)["error"]?["code"] == -32601)
        #expect(talk.outbox.isClean)
    }

    @Test(arguments: [("2025-11-25", "2025-11-25"), ("2025-06-18", "2025-06-18"), ("2024-11-05", "2025-11-25")])
    func theRevisionsBefore(asked: String, given: String) async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let talk = Conversation(box)
        // How a client finds out: anything but the errors of the new revision.
        talk.ask(0, "tools/list", modern: false)
        #expect(try await talk.answer(0)["error"]?["code"] == -32602)
        talk.ask(1, "initialize", ["protocolVersion": .string(asked), "capabilities": [:]], modern: false)
        let start = try await talk.answer(1)["result"]!
        #expect(start["protocolVersion"] == .string(given))
        #expect(start["serverInfo"]?["version"] == "9.9")
        #expect(start["resultType"] == nil)
        talk.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        talk.ask(2, "ping", modern: false)
        #expect(try await talk.answer(2)["result"] == [:])
        talk.ask(3, "tools/list", modern: false)
        #expect(try await talk.answer(3)["result"]?["tools"]?.items.count == 4)
        talk.ask(4, "tools/call", ["name": "espaco_em_disco", "arguments": [:]], modern: false)
        #expect(try await talk.answer(4)["result"]?["isError"] == false)
        talk.ask(5, "resources/list", modern: false)
        #expect(try await talk.answer(5)["error"]?["code"] == -32601)
        #expect(talk.outbox.all.count == 6)
    }

    @Test func aVersionOfTheFuture() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let talk = Conversation(box)
        talk.send([
            "jsonrpc": "2.0", "id": 1, "method": "server/discover",
            "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2099-01-01", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ])
        let error = try await talk.answer(1)["error"]!
        #expect(error["code"] == -32022)
        #expect(error["data"]?["requested"] == "2099-01-01")
        #expect(error["data"]?["supported"]?.items.first == "2026-07-28")
        talk.send([
            "jsonrpc": "2.0", "id": 2, "method": "tools/list",
            "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]],
        ])
        #expect(try await talk.answer(2)["error"]?["code"] == -32602)
    }

    static func nested(_ levels: Int) -> String {
        #"{"jsonrpc":"2.0","id":1,"method":"x","params":"# + String(repeating: #"{"a":"#, count: levels) + "1"
            + String(repeating: "}", count: levels) + "}"
    }

    @Test func nonsenseGetsAnErrorAndNothingElse() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let talk = Conversation(box)
        let nested = String(repeating: "[", count: 100_000)
        for (text, code) in [
            ("{", -32700), ("", -32700), (nested, -32700), (Self.nested(500), -32700), (Self.nested(50_000), -32700), ("\u{0}", -32700), ("[]", -32600), ("7", -32600), ("{}", -32600),
            (#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, -32600), (#"{"jsonrpc":"2.0","id":1}"#, -32600),
            (#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, -32600), (#"{"jsonrpc":"2.0","id":{},"method":"ping"}"#, -32600),
            (#"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, -32600), (#"{"jsonrpc":"2.0","id":1,"method":7}"#, -32600),
            (#"{"jsonrpc":"2.0","id":1,"method":"ping","params":[]}"#, -32602),
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":7}}"#, -32602),
        ] {
            let before = talk.outbox.all.count
            talk.server.receive(Data(text.utf8))
            #expect(talk.outbox.all.count == before + 1, "\(text.prefix(60))")
            #expect(talk.outbox.all.last?["error"]?["code"] == .int(code), "\(text.prefix(60))")
        }
        talk.server.receive(Data([0xFF, 0xFE, 0x00]))
        talk.server.receiveTooLong()
        let count = talk.outbox.all.count
        // Nobody waits for an answer to these.
        talk.send(["jsonrpc": "2.0", "method": "tools/call", "params": ["name": "procurar_projetos_parados"]])
        talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 5]])
        talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled"])
        talk.send(["jsonrpc": "2.0", "id": 9, "result": [:]])
        #expect(talk.outbox.all.count == count)
        #expect(box.savedPlans.isEmpty)

        for (index, params) in ([
            ["name": "apagar_tudo"], [:], ["name": 7], ["name": "ver_plano", "arguments": "x"],
        ] as [JSON]).enumerated() {
            talk.ask(.int(100 + index), "tools/call", params)
            #expect(try await talk.answer(.int(100 + index))["error"]?["code"] == -32602)
        }
        talk.ask(200, "tools/list", ["cursor": "x"])
        #expect(try await talk.answer(200)["error"]?["code"] == -32602)
        #expect(talk.outbox.isClean)
    }

    @Test func aRefusalIsAnAnswerOfTheTool() async throws {
        let box = try Sandbox(enabled: false)
        defer { box.remove() }
        let talk = Conversation(box)
        talk.ask(1, "tools/call", ["name": "espaco_em_disco"])
        let result = try await talk.answer(1)["result"]!
        #expect(result["isError"] == true)
        #expect(result["content"]?.items.first?["text"]?.text?.contains("faxina mcp --enable") == true)
    }

    /// Settings that wait to be read, to act while a call is going on.
    private func held(_ box: Sandbox) -> (Toolbox, DispatchSemaphore, @Sendable () -> Int) {
        let gate = DispatchSemaphore(value: 0)
        let asked = Counter()
        let tools = Toolbox(
            config: {
                if asked.add() == 1 { gate.wait() }
                return box.settings.config
            }, plans: box.plans, assistants: box.assistants, suggestions: box.suggestions, space: { nil }, home: box.home)
        return (tools, gate, { asked.value })
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() -> Int { lock.withLock { count += 1; return count } }
        var value: Int { lock.withLock { count } }
    }

    @Test func aCancelledCallSaysAndSavesNothing() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("loja")
        let (tools, gate, asked) = held(box)
        let talk = Conversation(box, tools: tools)
        talk.ask("s", "tools/call", ["name": "procurar_projetos_parados"], token: "p")
        while asked() == 0 { try await Task.sleep(for: .milliseconds(5)) }
        // The same id again, while the first is going on.
        talk.ask("s", "tools/call", ["name": "espaco_em_disco"])
        #expect(try await talk.answer("s")["error"]?["code"] == -32600)
        talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": "s"]])
        gate.signal()
        // Another one goes through, by when the first has ended.
        talk.ask(2, "tools/call", ["name": "espaco_em_disco"])
        _ = try await talk.answer(2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(talk.outbox.all.count == 2)
        #expect(box.savedPlans.isEmpty)
    }

    /// The first call ends while the second one is running.
    @Test func anIdUsedAgainStillGetsItsAnswer() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let gates = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let asked = Counter()
        let hasEnded = Counter()
        let tools = Toolbox(
            config: {
                let turn = asked.add()
                gates[turn - 1].wait()
                if turn == 1 { _ = hasEnded.add() }
                throw CancellationError()
            }, plans: box.plans, assistants: box.assistants, suggestions: box.suggestions, space: { nil }, home: box.home)
        let talk = Conversation(box, tools: tools)
        for turn in 1...2 {
            talk.ask(1, "tools/call", ["name": "ver_plano", "arguments": ["plano": "x"]])
            while asked.value < turn { try await Task.sleep(for: .milliseconds(5)) }
            if turn == 1 { talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]]) }
        }
        gates[0].signal()
        while hasEnded.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(talk.outbox.all.isEmpty)
        gates[1].signal()
        #expect(try await talk.answer(1)["result"]?["isError"] == true)
        await talk.server.close(within: .seconds(20))
        #expect(talk.outbox.all.count == 1)
    }

    @Test func aCancelledCallCountsUntilItStops() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let (tools, gate, asked) = held(box)
        let talk = Conversation(box, tools: tools, mostCalls: 1)
        talk.ask(1, "tools/call", ["name": "procurar_projetos_parados"])
        while asked() == 0 { try await Task.sleep(for: .milliseconds(5)) }
        talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]])
        talk.ask(2, "tools/call", ["name": "ver_plano"])
        #expect(try await talk.answer(2)["error"]?["code"] == -32603)
        gate.signal()
        await talk.server.close(within: .seconds(20))
        talk.ask(3, "tools/call", ["name": "ver_plano"])
        #expect(try await talk.answer(3)["result"]?["isError"] == true)
        #expect(talk.outbox.answer(1) == nil)
    }

    @Test func closingStopsTheSearch() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("loja")
        let (tools, gate, asked) = held(box)
        let talk = Conversation(box, tools: tools)
        talk.ask(1, "tools/call", ["name": "procurar_projetos_parados"])
        while asked() == 0 { try await Task.sleep(for: .milliseconds(5)) }
        async let closed: Void = talk.server.close(within: .seconds(20))
        try await Task.sleep(for: .milliseconds(50))
        gate.signal()
        await closed
        #expect(talk.outbox.all.isEmpty)
        #expect(box.savedPlans.isEmpty)
    }

    @Test func progressComesBeforeTheAnswer() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("loja")
        let talk = Conversation(box)
        talk.ask(1, "tools/call", ["name": "procurar_projetos_parados"], token: 77)
        _ = try await talk.answer(1)
        let all = talk.outbox.all
        #expect(all.last?["id"] == 1)
        let notices = all.dropLast()
        #expect(!notices.isEmpty)
        for notice in notices {
            #expect(notice["method"] == "notifications/progress")
            #expect(notice["params"]?["progressToken"] == 77)
            #expect(!notice.line.contains("loja"))
        }
        #expect(notices.compactMap { $0["params"]?["progress"]?.number } == Array(1...notices.count))
        // Without a token nobody asked for them.
        talk.ask(2, "tools/call", ["name": "procurar_projetos_parados"])
        _ = try await talk.answer(2)
        #expect(talk.outbox.all.count == all.count + 1)
    }
}

@Suite struct LineReaderTests {
    private func lines(_ text: String, longest: Int = 10) -> [LineReader.Line] {
        var ends: [Int32] = [0, 0]
        pipe(&ends)
        defer { close(ends[0]) }
        let data = Array(text.utf8)
        _ = write(ends[1], data, data.count)
        close(ends[1])
        var reader = LineReader(ends[0], longest: longest)
        var found: [LineReader.Line] = []
        while let line = reader.next() { found.append(line) }
        return found
    }

    @Test func oneMessageALine() {
        let whole = { (text: String) in LineReader.Line.whole(Data(text.utf8)) }
        #expect(lines("a\nbc\r\n\n\nd") == [whole("a"), whole("bc")])
        #expect(lines("0123456789\n01234567890\nok\n") == [whole("0123456789"), .tooLong, whole("ok")])
        let long = String(repeating: "x", count: 20_000)
        #expect(lines(long + "\nok\n" + long) == [.tooLong, whole("ok")])
        #expect(lines("") == [])
    }
}

/// The program itself, talking through pipes.
@Suite struct ProgramTests {
    private final class Program {
        let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private var lines: LineReader

        init(_ arguments: [String], home: URL) throws {
            // Next to the tests that were built with it.
            let folder = Bundle(for: Program.self).bundleURL.deletingLastPathComponent()
            process.executableURL = folder.appendingPathComponent("faxina")
            process.arguments = arguments
            process.environment = ["CFFIXED_USER_HOME": home.path, "HOME": home.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            lines = LineReader(output.fileHandleForReading.fileDescriptor)
            try process.run()
            // Only the program keeps this end, so that reading ends with it.
            try output.fileHandleForWriting.close()
        }

        func send(_ message: JSON) throws { try input.fileHandleForWriting.write(contentsOf: message.data + Data("\n".utf8)) }
        func next() -> JSON? {
            if case .whole(let data)? = lines.next() { JSON(data) } else { nil }
        }
        func send(text: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8)) }
        func end() throws { try input.fileHandleForWriting.close() }
    }

    @Test func talksThroughPipesAndEndsWithThem() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("loja")
        try ConfigStore.createUserConfig(root: box.url("codigo").path, at: box.url(".faxina/config.json"))
        let program = try Program(["mcp"], home: box.home)
        defer { if program.process.isRunning { program.process.terminate() } }
        try program.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        #expect(program.next()?["result"]?["protocolVersion"] == "2025-11-25")
        try program.send([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "procurar_projetos_parados"],
        ])
        let answer = try #require(program.next()?["result"])
        #expect(answer["isError"] == false)
        #expect(!answer.line.contains(Sandbox.person))
        // Worked on a day ago or less: active, with the 30 days of the default settings.
        #expect(answer.line.contains("total_de_itens"))
        #expect(box.savedPlans.count == 1)
        // On the thread that reads, with the stack that it has.
        for levels in [40, 500, 50_000] {
            try program.send(text: ServerTests.nested(levels))
            #expect(program.next()?["error"]?["code"] == (levels < 64 ? -32601 : -32700))
        }

        try program.end()
        #expect(program.next() == nil)
        program.process.waitUntilExit()
        #expect(program.process.terminationStatus == 0)
    }

    /// It has the other end open, but does not read: nobody would tell the program to stop.
    @Test func endsWhenNobodyReads() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let program = try Program(["mcp"], home: box.home)
        defer { if program.process.isRunning { program.process.terminate() } }
        let list: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": modernMeta]]
        for _ in 0..<60 { try program.send(list) }
        try program.end()
        let limit = ContinuousClock.now + .seconds(30)
        while program.process.isRunning, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!program.process.isRunning)
    }

    @Test func turningItOnTakesATerminal() throws {
        let box = try Sandbox(enabled: false)
        defer { box.remove() }
        let program = try Program(["mcp", "--enable"], home: box.home)
        try? program.end()
        program.process.waitUntilExit()
        #expect(program.process.terminationStatus != 0)
        #expect(try !box.assistants.isEnabled())

        try box.assistants.setEnabled(true)
        let off = try Program(["mcp", "--disable"], home: box.home)
        off.process.waitUntilExit()
        #expect(try !box.assistants.isEnabled())
    }
}
