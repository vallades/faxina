import FaxinaCore
import Foundation
import Testing

private func entry(
    _ operationID: String = "op-1", outcome: HistoryEntry.Outcome = .started,
    date: Date = Date(timeIntervalSinceReferenceDate: 800_000_000.123456), path: String = "/exemplo/projeto/build",
    trashPath: String? = nil, detail: String? = nil
) -> HistoryEntry {
    HistoryEntry(
        date: date, operationID: operationID, planID: "plano", ruleID: "regra", path: path,
        action: .delete, size: 1234, outcome: outcome, trashPath: trashPath, detail: detail)
}

private func store(in folder: URL) -> HistoryStore {
    HistoryStore(fileURL: folder.appendingPathComponent("estado/history.jsonl"))
}

private func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attributes[.posixPermissions] as? NSNumber).intValue
}

private func text(of url: URL) throws -> String {
    String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

private func appendRaw(_ text: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

@Suite struct HistoryStoreTests {
    @Test func missingFileMeansNoEntries() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            let entries = try history.entries()
            #expect(entries.isEmpty)
            // Reading creates nothing.
            #expect(!FileManager.default.fileExists(atPath: history.fileURL.deletingLastPathComponent().path))
        }
    }

    @Test func emptyFileMeansNoEntries() throws {
        try withTemporaryDirectory { folder in
            let history = HistoryStore(fileURL: folder.appendingPathComponent("history.jsonl"))
            try write("", to: history.fileURL)
            let entries = try history.entries()
            #expect(entries.isEmpty)
        }
    }

    @Test func entriesRoundTripOldestFirst() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            let written = [
                entry("a", date: Date()),
                entry("a", outcome: .trashed, date: Date(), trashPath: "/exemplo/lixeira/build"),
                entry("b", outcome: .partial, path: "/exemplo/com \"aspas\"\ne quebra de linha", detail: "parou"),
            ]
            for item in written { try history.append(item) }
            #expect(try history.entries() == written)
            #expect(try text(of: history.fileURL).split(separator: "\n").count == written.count)
            #expect(try text(of: history.fileURL).hasSuffix("\n"))
        }
    }

    @Test func createsPrivateFolderAndFile() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            try history.append(entry())
            #expect(try permissions(of: history.fileURL.deletingLastPathComponent()) == 0o700)
            #expect(try permissions(of: history.fileURL) == 0o600)

            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: history.fileURL.path)
            try history.append(entry())
            #expect(try permissions(of: history.fileURL) == 0o600)
        }
    }

    @Test func appendNeverRewritesWhatIsThere() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            try history.append(entry("a"))
            try appendRaw("linha estragada\n", to: history.fileURL)
            let before = try text(of: history.fileURL)
            try history.append(entry("b"))
            #expect(try text(of: history.fileURL).hasPrefix(before))
        }
    }

    @Test func damagedLinesAreSkipped() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            try history.append(entry("a"))
            try appendRaw("isto não é JSON\n\n{\"operationID\":\"x\"}\n", to: history.fileURL)
            let handle = try FileHandle(forWritingTo: history.fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0xFF, 0xFE, 0x0A]))
            try handle.close()
            try history.append(entry("b"))
            #expect(try history.entries().map(\.operationID) == ["a", "b"])
        }
    }

    @Test func appendAfterTruncatedLineStartsANewOne() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            try history.append(entry("a"))
            try appendRaw("{\"operationID\":\"cortad", to: history.fileURL)
            #expect(try history.entries().map(\.operationID) == ["a"])

            try history.append(entry("b"))
            try history.append(entry("c"))
            #expect(try history.entries().map(\.operationID) == ["a", "b", "c"])
            #expect(try text(of: history.fileURL).contains("cortad\n{"))
        }
    }

    @Test(arguments: [true, false])
    func refusesAFileThatIsASymbolicLink(targetExists: Bool) throws {
        try withTemporaryDirectory { folder in
            let target = folder.appendingPathComponent("alvo.txt")
            if targetExists { try write("intacto\n", to: target) }
            let history = HistoryStore(fileURL: folder.appendingPathComponent("history.jsonl"))
            try FileManager.default.createSymbolicLink(at: history.fileURL, withDestinationURL: target)

            #expect(throws: HistoryStoreError.symbolicLink(history.fileURL.path)) { try history.append(entry()) }
            #expect(throws: HistoryStoreError.symbolicLink(history.fileURL.path)) { _ = try history.entries() }
            if targetExists {
                #expect(try text(of: target) == "intacto\n")
            } else {
                #expect(!FileManager.default.fileExists(atPath: target.path))
            }
        }
    }

    @Test func refusesAFolderThatIsASymbolicLink() throws {
        try withTemporaryDirectory { folder in
            let real = folder.appendingPathComponent("real")
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            let link = folder.appendingPathComponent("estado")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let history = store(in: folder)

            #expect(throws: HistoryStoreError.self) { try history.append(entry()) }
            #expect(throws: HistoryStoreError.self) { _ = try history.entries() }
            #expect(try FileManager.default.contentsOfDirectory(atPath: real.path) == [])
        }
    }

    @Test func refusesAFileWithAnotherName() throws {
        try withTemporaryDirectory { folder in
            let other = folder.appendingPathComponent("outro.txt")
            try write("intacto\n", to: other)
            let history = HistoryStore(fileURL: folder.appendingPathComponent("history.jsonl"))
            try FileManager.default.linkItem(at: other, to: history.fileURL)

            #expect(throws: HistoryStoreError.hardLink(history.fileURL.path)) { try history.append(entry()) }
            #expect(try text(of: other) == "intacto\n")
        }
    }

    @Test func refusesSomethingThatIsNotAFile() throws {
        try withTemporaryDirectory { folder in
            let directory = HistoryStore(fileURL: folder.appendingPathComponent("pasta"))
            try FileManager.default.createDirectory(at: directory.fileURL, withIntermediateDirectories: true)
            #expect(throws: HistoryStoreError.self) { try directory.append(entry()) }
            #expect(throws: HistoryStoreError.self) { _ = try directory.entries() }

            let pipe = HistoryStore(fileURL: folder.appendingPathComponent("cano"))
            try #require(mkfifo(pipe.fileURL.path, 0o600) == 0)
            #expect(throws: HistoryStoreError.self) { try pipe.append(entry()) }
            #expect(throws: HistoryStoreError.self) { _ = try pipe.entries() }
        }
    }

    @Test func appendThrowsWhenItCannotWrite() throws {
        try withTemporaryDirectory { folder in
            let history = store(in: folder)
            try history.append(entry("a"))
            let files = FileManager.default
            try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: history.fileURL.path)
            defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: history.fileURL.path) }

            #expect {
                try history.append(entry("b"))
            } throws: { error in
                error.localizedDescription.hasPrefix("Não foi possível gravar o histórico")
            }
            #expect(try history.entries().map(\.operationID) == ["a"])
        }
    }
}
