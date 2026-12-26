import Foundation
import Testing

@testable import FaxinaCore

@Suite struct NetworkSamplerTests {
    private typealias Count = NetworkTotal.Count

    private func flows(_ second: String, first: String = "Outro.9,999,999,\n") -> [NetworkFlow]? {
        NetworkSampler.flows(in: Data((",bytes_in,bytes_out,\n" + first + ",bytes_in,bytes_out,\n" + second).utf8))
    }

    /// The first sample goes back to when each connection began.
    @Test func onlyTheSecondSampleCounts() {
        #expect(
            flows("Navegador A.12,300,20,\ncom.exemplo, x.7,0,5,\n")
                == [
                    NetworkFlow(pid: 12, name: "Navegador A", received: 300, sent: 20),
                    NetworkFlow(pid: 7, name: "com.exemplo, x", received: 0, sent: 5),
                ])
        #expect(flows("") == [])
    }

    @Test func aReportItDoesNotUnderstandIsNotUsed() {
        #expect(flows("Navegador.12,300,\n") == nil)
        #expect(flows("Navegador,300,20,\n") == nil)
        #expect(flows("Navegador.12,-3,20,\n") == nil)
        #expect(flows("Navegador.12,3 MiB,20,\n") == nil)
        #expect(NetworkSampler.flows(in: Data()) == nil)
        #expect(NetworkSampler.flows(in: Data(",bytes_in,bytes_out,\nA.1,2,3,\n".utf8)) == nil)
        #expect(NetworkSampler.flows(in: Data(",rx,tx,\nA.1,2,3,\n,rx,tx,\nA.1,2,3,\n".utf8)) == nil)
    }

    @Test func theChangeLeavesOutWhatBeganToCountAgain() {
        let before = NetworkTotal(interfaces: [
            "en0": Count(received: 100, sent: 10, packets: 5), "en7": Count(received: 900, sent: 90, packets: 9),
        ])
        let after = NetworkTotal(interfaces: [
            "en0": Count(received: 150, sent: 30, packets: 8), "en7": Count(received: 3, sent: 1, packets: 1),
            "en9": Count(received: 5000, sent: 5000, packets: 50),
        ])
        #expect(after.change(since: before) == Count(received: 50, sent: 20, packets: 3))
        #expect(after.change(since: NetworkTotal(interfaces: [:])) == nil)
        #expect(after.all == Count(received: 5153, sent: 5031, packets: 59))
    }

    /// `nettop` uses a good part of a core when its input is empty.
    @Test func theInputCanStayOpen() throws {
        func read(open: Bool) throws -> Int32 {
            try ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:],
                keepsInputOpen: open, timeout: open ? 0.5 : 60
            ).status
        }
        #expect(try read(open: false) == 0)
        #expect(throws: ProcessRunner.Failure.self) { try read(open: true) }
    }

    /// The deadline is also for one that closes its outputs and goes on.
    @Test func theDeadlineCountsAfterTheOutputsClose() {
        let start = Date()
        #expect(throws: ProcessRunner.Failure.self) {
            try ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec >&- 2>&-; sleep 60"],
                environment: ["PATH": "/bin:/usr/bin"], timeout: 0.5)
        }
        #expect(Date().timeIntervalSince(start) < 50)
    }

    /// It is asked to end first, and has time to put away what it has in hand.
    @Test func whoClosedItsOutputsIsAlsoAskedToEnd() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = "trap 'echo x > asked; exit 0' TERM; exec >&- 2>&-; while :; do sleep 0.1; done"
        #expect(throws: ProcessRunner.Failure.self) {
            try ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                environment: ["PATH": "/bin:/usr/bin"], directory: folder, timeout: 2, grace: 60)
        }
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("asked").path))
    }

    @Test func aProcessWithoutAFileGoesByItsShortName() {
        #expect(ProcessSampler.owner(of: 1, path: "mDNSResponder", openApps: [:]).name == "mDNSResponder")
        #expect(
            ProcessSampler.owner(of: 1, path: "Atlas", openApps: [1: "/Applications/Atlas.app"]).appPath
                == "/Applications/Atlas.app")
    }
}
