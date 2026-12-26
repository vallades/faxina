import Foundation
import Testing

@testable import FaxinaCore

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [UpdateFetcher.Place] = []
    func add(_ place: UpdateFetcher.Place) { lock.withLock { list.append(place) } }
    var all: [UpdateFetcher.Place] { lock.withLock { list } }
}

private func feed(_ items: String, before: String = "") -> Data {
    Data("<?xml version=\"1.0\"?>\(before)<rss xmlns:sparkle=\"x\"><channel>\(items)</channel></rss>".utf8)
}

extension FileSandbox {
    fileprivate func app(_ name: String, _ content: [String: Any], receipt: Bool = false) throws {
        try folder("Applications/\(name).app/Contents")
        try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path("Applications/\(name).app/Contents/Info.plist")))
        if receipt { try file("Applications/\(name).app/Contents/_MASReceipt/receipt", kilobytes: 1) }
    }

    fileprivate func brew(_ answer: String, status: Int = 0) throws {
        try file("bin/brew")
        let script = "#!/bin/sh\necho \"$@|$HOMEBREW_NO_AUTO_UPDATE|$HOMEBREW_NO_ANALYTICS|$https_proxy\" > '\(path("brew.txt"))'\ncat <<'FIM'\n\(answer)\nFIM\nexit \(status)\n"
        try Data(script.utf8).write(to: URL(fileURLWithPath: path("bin/brew")))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("bin/brew"))
    }

    fileprivate func checker(_ fetch: @escaping @Sendable (UpdateFetcher.Place) async throws -> Data) -> UpdateChecker {
        UpdateChecker(
            config: config([]), home: home, applications: [URL(fileURLWithPath: path("Applications"))],
            caskrooms: [URL(fileURLWithPath: path("Caskroom"))], toolFolders: [path("bin")], fetcher: UpdateFetcher(fetch: fetch),
            country: "BR", system: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0), ownID: "org.faxina.app")
    }
}

@Suite struct UpdateTests {
    @Test func comparesVersions() {
        for (new, old) in [
            ("1.10", "1.9"), ("2", "1.9.9"), ("1.0.1", "1.0"), ("2.0", "2.0b1"), ("2.0b2", "2.0b1"), ("1.0.0.1", "1"),
            ("99999999999999999999999", "99999999999999999999998"), ("10", "9"), ("2026.1", "2025.12"), ("v1.4", "1.3"),
        ] {
            #expect(UpdateAnswers.isNewer(new, than: old), "\(new) \(old)")
            #expect(!UpdateAnswers.isNewer(old, than: new), "\(old) \(new)")
        }
        for (a, b) in [("1.0", "1"), ("1.0", "1.0.0"), ("01.2", "1.2"), ("1-2", "1.2"), ("v1.3", "1.3")] {
            #expect(!UpdateAnswers.isNewer(a, than: b) && !UpdateAnswers.isNewer(b, than: a), "\(a) \(b)")
        }
        #expect(!UpdateAnswers.isVersion("1.0\u{202E}") && !UpdateAnswers.isVersion("") && !UpdateAnswers.isVersion("; rm"))
        #expect(!UpdateAnswers.isVersion(String(repeating: "1", count: 41)) && UpdateAnswers.isVersion("1.2 (345)"))
    }

    @Test func onlyAsksSafeAddresses() throws {
        for text in [
            "http://example.com/feed", "https://user:pass@example.com/", "https://localhost/x", "https://127.0.0.1/x",
            "https://[::1]/x", "https://router.local/x", "https://nas.corp/x", "https://nas.localdomain/x", "https://intranet/x", "https://example.com:8080/x", "file:///etc/hosts",
            "https://2130706433/", "ftp://example.com", "https://0x7f.1/",
        ] {
            let url = try #require(URL(string: text))
            #expect(!UpdateFetcher.isSafe(url), "\(text)")
            #expect(UpdateFetcher.address(.feed(url)) == nil && !UpdateFetcher.mayFollow(url, from: .feed(url)))
        }
        let good = try #require(URL(string: "https://updates.example.com/appcast.xml?a=1"))
        #expect(UpdateFetcher.address(.feed(good)) == good)
        let store = UpdateFetcher.Place.appStore(ids: ["org.example.a", "org.example.b"], country: "br")
        #expect(
            UpdateFetcher.address(store)?.absoluteString
                == "https://itunes.apple.com/lookup?bundleId=org.example.a,org.example.b&country=br&entity=macSoftware")
        #expect(!UpdateFetcher.mayFollow(good, from: store) && UpdateFetcher.mayFollow(good, from: .feed(good)))
        #expect(!UpdateFetcher.mayFollow(try #require(URL(string: "https://evilapple.com/")), from: store))
        #expect(UpdateFetcher.address(.appStore(ids: ["a.b&x=1"], country: "br")) == nil)
        #expect(UpdateFetcher.address(.appStore(ids: ["a.b"], country: "b&")) == nil && UpdateFetcher.address(.appStore(ids: [], country: "br")) == nil)
    }

    @Test func readsTheFeedOfAnApp() throws {
        let answer = try UpdateAnswers.feed(feed("""
            <item><title>x</title><sparkle:version>200</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion><description><![CDATA[<b>9999</b>]]></description></item>
            <item><enclosure url="https://x" sparkle:version="100" sparkle:shortVersionString="1.0"/>
            <sparkle:deltas><enclosure sparkle:version="999"/></sparkle:deltas></item>
            <item><sparkle:version>300</sparkle:version><sparkle:channel>beta</sparkle:channel></item>
            <item><enclosure sparkle:version="400" sparkle:os="windows"/></item>
            <item><sparkle:version>$(rm)</sparkle:version></item>
            """))
        let items = answer.items
        #expect(answer.hasUnknown)
        #expect(items.map(\.build) == ["200", "100"] && items.map(\.version) == ["2.0", "1.0"] && items[0].minimumSystem == "14.0")
    }

    /// Neither a file of this Mac nor another address is read because an answer asks.
    @Test func doesNotReadWhatAnAnswerPointsTo() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try Data("123".utf8).write(to: URL(fileURLWithPath: box.path("secret")))
        let items = try UpdateAnswers.feed(
            feed("<item><sparkle:version>&x;</sparkle:version></item>", before: "<!DOCTYPE rss [<!ENTITY x SYSTEM \"file://\(box.path("secret"))\">]>"))
        #expect(items.items.isEmpty)
    }

    @Test func refusesBrokenAndHostileAnswers() {
        let bomb = "<!DOCTYPE rss [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;\">]>"
        for data in [
            Data(), Data("<html>erro</html>".utf8), Data("{}".utf8), feed("<item>").dropLast(20), feed("<item><title>&b;</title></item>", before: bomb),
            feed(String(repeating: "<a>", count: 60) + String(repeating: "</a>", count: 60)),
        ] {
            #expect(throws: UpdateFetcher.Failure.self) { try UpdateAnswers.feed(data) }
        }
        for text in ["", "[]", "{\"results\": 1}", "<x/>"] {
            #expect(throws: UpdateFetcher.Failure.self) { try UpdateAnswers.store(Data(text.utf8)) }
            #expect(throws: UpdateFetcher.Failure.self) { try UpdateAnswers.brew(Data(text.utf8)) }
        }
    }

    @Test func asksEachOneOnlyWhereItUpdates() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        func info(_ id: String, _ version: String, _ build: String, _ feed: String? = nil) -> [String: Any] {
            var info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": build]
            info["SUFeedURL"] = feed
            return info
        }
        try box.app("Loja", info("org.example.store", "1.0", "1", "https://loja.example.com/x"), receipt: true)
        try box.app("Loja iPhone", info("org.example.phone", "1.0", "1"), receipt: true)
        try box.app("Loja futura", info("org.example.future", "1.0", "1"), receipt: true)
        try box.app("Fora da loja", info("org.example.gone", "1.0", "1"), receipt: true)
        try box.app("Feed", info("org.example.feed", "1.0", "100", "https://feed.example.com/x"))
        try box.app("Feed novo demais", info("org.example.feed2", "1.0", "100", "https://feed2.example.com/x"))
        try box.app("Feed fora", info("org.example.feed3", "1.0", "100", "https://feed3.example.com/x"))
        try box.app("Feed inseguro", info("org.example.feed4", "1.0", "100", "http://feed4.example.com/x"))
        try box.app("Cask", info("org.example.cask", "3.0", "3"))
        try box.app("Cask em dia", info("org.example.cask2", "3.0", "3"))
        try box.app("Nada", info("org.example.none", "4.0", "4"))
        // Homebrew goes by what it installed: this one updated by itself.
        try box.app("Cask novo", info("org.example.cask3", "3.1", "3"))
        try box.app("Cask estranho", info("org.example.cask4", "3.0", "3"))
        try box.app("Cask preso", info("org.example.cask5", "3.0", "3"))
        try box.app("Sistema", info("com.apple.Something", "1", "1", "https://apple.example.com/x"))
        try box.app("Faxina", info("org.faxina.app", "0", "0", "https://faxina.example.com/x"))
        for (cask, name) in [("cask", "Cask"), ("cask2", "Cask em dia"), ("cask3", "Cask novo"), ("cask4", "Cask estranho"), ("cask5", "Cask preso"), ("feed", "Feed")] {
            try box.folder("Caskroom/\(cask)/1")
            try FileManager.default.createSymbolicLink(
                atPath: box.path("Caskroom/\(cask)/1/\(name).app"), withDestinationPath: box.path("Applications/\(name).app"))
        }
        try box.brew("""
            {"formulae": [{"name": "wget", "installed_versions": ["1.0", "1.1"], "current_version": "1.2", "pinned": false},
            {"name": "preso", "installed_versions": ["1.0"], "current_version": "2.0", "pinned": true},
            {"name": "cask", "installed_versions": ["1.0"], "current_version": "2.0", "pinned": false},
            {"name": "a;b", "installed_versions": ["1.0"], "current_version": "2.0", "pinned": false}],
            "casks": [{"name": "cask", "installed_versions": ["3.0,55"], "current_version": "3.1,66"},
            {"name": "cask3", "installed_versions": ["3.0"], "current_version": "3.1"},
            {"name": "cask4", "installed_versions": ["3.0"], "current_version": "2:0/1"},
            {"name": "cask5", "installed_versions": ["3.0"], "current_version": "3.1", "pinned": true},
            {"name": "feed", "installed_versions": ["1.0"], "current_version": "2.0"}]}
            """)
        let asked = Asked()
        let checker = box.checker { place in
            asked.add(place)
            switch place {
            case .appStore:
                return Data("""
                    {"resultCount": 3, "results": [{"bundleId": "ORG.example.store", "version": "1.1", "kind": "mac-software", "minimumOsVersion": "14.0"},
                    {"bundleId": "org.example.store", "version": "7.0", "kind": "software"},
                    {"bundleId": "org.example.phone", "version": "9.0", "kind": "software"},
                    {"bundleId": "org.example.future", "version": "2.0", "kind": "mac-software", "minimumOsVersion": "26.0"}]}
                    """.utf8)
            case .feed(let url) where url.host() == "feed.example.com":
                return feed("<item><sparkle:version>100</sparkle:version></item><item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString></item><item><sparkle:version>130</sparkle:version><sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion></item>")
            case .feed(let url) where url.host() == "feed2.example.com":
                return feed("<item><sparkle:version>130</sparkle:version><sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion></item>")
            case .feed: throw UpdateFetcher.Failure("o servidor demorou demais")
            }
        }

        let preview = checker.preview()
        #expect(asked.all.isEmpty && !box.exists("brew.txt"))
        #expect(preview.appStore == 4 && preview.usesHomebrew && preview.silent == 2)
        #expect(preview.hosts == ["feed.example.com", "feed2.example.com", "feed3.example.com"])

        let items = try await checker.check(checker.preview())
        let status = Dictionary(uniqueKeysWithValues: items.map { ($0.path == nil ? "brew " + $0.name : $0.name, $0.status) })
        #expect(status["Loja"] == .outdated("1.1") && status["Loja futura"] == .needsSystem("2.0"))
        #expect(status["Feed"] == .outdated("1.2") && status["Feed novo demais"] == .needsSystem("130"))
        #expect(status["Cask"] == .outdated("3.1") && status["Cask em dia"] == .notListed && status["Cask novo"] == .current && status["brew wget"] == .outdated("1.2"))
        for name in ["Loja iPhone", "Fora da loja", "Feed fora", "Feed inseguro", "Nada", "Cask estranho", "Cask preso"] {
            guard case .unknown? = status[name] else { return #expect(Bool(false), "\(name)") }
        }
        #expect(items.count == 16 && Set(items.map(\.id)).count == 16)
        #expect(status["Feed inseguro"] == .unknown("o endereço que está dentro do app não é seguro"))
        #expect(asked.all.count == 4 && asked.all.filter { if case .appStore(_, "br") = $0 { true } else { false } }.count == 1)
        #expect(UpdateChecker.command(items) == "brew upgrade --formula wget cask && brew upgrade --cask cask")
        #expect(try String(contentsOfFile: box.path("brew.txt"), encoding: .utf8) == "outdated --json=v2|1|1|\n")
    }

    @Test func oneSourceFailingDoesNotStopTheOthers() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app("Loja", ["CFBundleIdentifier": "org.example.store", "CFBundleVersion": "1"], receipt: true)
        try box.brew("erro", status: 1)
        let checker = box.checker { _ in throw UpdateFetcher.Failure("o Mac está sem internet") }
        let items = try await checker.check(checker.preview())
        #expect(items.map(\.name) == ["Loja", "Homebrew"] && items[0].status == .unknown("o Mac está sem internet"))
        #expect(UpdateChecker.command(items) == nil)
    }

    @Test func cancelling() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app("Feed", ["CFBundleIdentifier": "org.example.feed", "CFBundleVersion": "1", "SUFeedURL": "https://feed.example.com/x"])
        let checker = box.checker { _ in
            try await Task.sleep(for: .seconds(60))
            return Data()
        }
        let task = Task { try await checker.check(checker.preview()) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func status(
        of version: [String: Any], receipt: Bool = false, _ answer: @escaping @Sendable () -> Data
    ) async throws -> UpdateItem.Status {
        let box = try FileSandbox()
        defer { box.remove() }
        var info: [String: Any] = ["CFBundleIdentifier": "org.example.app", "SUFeedURL": "https://feed.example.com/x"]
        info.merge(version) { $1 }
        try box.app("App", info, receipt: receipt)
        let checker = box.checker { _ in answer() }
        return try #require(try await checker.check(checker.preview()).first).status
    }

    /// Neither up to date nor outdated without proof.
    @Test func saysThatItDoesNotKnow() async throws {
        @Sendable func item(_ build: String) -> String { "<item><sparkle:version>\(build)</sparkle:version></item>" }
        let store = Data("{\"results\": [{\"bundleId\": \"org.example.app\", \"version\": \"2.0\", \"kind\": \"mac-software\"}]}".utf8)
        #expect(try await status(of: ["CFBundleVersion": "100"]) { feed(item("100") + item("90")) } == .current)
        for unknown in [
            try await status(of: [:]) { feed(item("100")) },
            try await status(of: [:], receipt: true) { store },
            try await status(of: ["CFBundleVersion": "100"]) { feed(item("200-β") + item("100")) },
            try await status(of: ["CFBundleVersion": "100"]) { feed("<item><enclosure url=\"x\"/></item>" + item("100")) },
            try await status(of: ["CFBundleVersion": "500"]) { feed(item("3")) },
            try await status(of: ["CFBundleVersion": "500"]) { feed("") },
        ] {
            guard case .unknown = unknown else { return #expect(Bool(false), "\(unknown)") }
        }
        // What is new is new, whatever else is there.
        #expect(try await status(of: ["CFBundleVersion": "100"]) { feed(item("β") + item("200")) } == .outdated("200"))
    }

    /// Offline, Homebrew goes on with the list it had and ends well.
    @Test func anOldListOfHomebrewIsNotAnAnswer() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.brew("{\"formulae\": [], \"casks\": []}")
        let path = box.path("bin/brew")
        let script = try String(contentsOfFile: path, encoding: .utf8)
        let checker = box.checker { _ in Data() }
        #expect(try await checker.check(checker.preview()).isEmpty)
        try Data((script.replacingOccurrences(of: "exit 0", with: "echo 'Warning: x: update failed, falling back to cached version.' >&2")).utf8)
            .write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let items = try await checker.check(checker.preview())
        #expect(items.map(\.status) == [.unknown("o Homebrew não conseguiu baixar a lista de versões")])
    }

    @Test func cancellingEndsHomebrew() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.brew("{}")
        let path = box.path("bin/brew")
        try Data("#!/bin/sh\necho x > '\(box.path("started"))'\nsleep 30\necho x > '\(box.path("ended"))'\n".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let checker = box.checker { _ in Data() }
        let task = Task { try await checker.check(checker.preview()) }
        while !box.exists("started") { try await Task.sleep(for: .milliseconds(20)) }
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(15) && !box.exists("ended"))
    }

    @Test func aRegionWithoutAStoreAsksAnother() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app("Loja", ["CFBundleIdentifier": "org.example.store", "CFBundleVersion": "1"], receipt: true)
        for (region, country) in [("419", "us"), ("001", "us"), ("PT", "pt")] {
            let asked = Asked()
            let checker = UpdateChecker(
                config: box.config([]), home: box.home, applications: [URL(fileURLWithPath: box.path("Applications"))], caskrooms: [],
                toolFolders: [], fetcher: UpdateFetcher { asked.add($0); return Data() }, country: region, ownID: nil)
            _ = try await checker.check(checker.preview())
            #expect(asked.all == [.appStore(ids: ["org.example.store"], country: country)])
        }
    }

    @Test func onlyWhatWasShownIsAsked() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app("Feed", ["CFBundleIdentifier": "org.example.feed", "SUFeedURL": "https://feed.example.com/x"])
        try box.app("Loja", ["CFBundleIdentifier": "org.example.store"], receipt: true)
        let checker = box.checker { _ in Data() }
        let shown = checker.preview()
        #expect(shown.fits(in: shown) && !shown.fits(in: UpdateChecker.Preview()))
        try box.app("Outro", ["CFBundleIdentifier": "org.example.other", "SUFeedURL": "https://other.example.com/x"])
        #expect(!checker.preview().fits(in: shown) && shown.fits(in: checker.preview()))
    }

    // MARK: - The connection, without connecting

    @Test func theSessionKeepsAndSaysNothing() throws {
        let configuration = UpdateFetcher.configuration()
        #expect(configuration.httpCookieStorage == nil && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.urlCredentialStorage == nil)
        #expect(configuration.timeoutIntervalForRequest <= 15 && configuration.timeoutIntervalForResource <= 30)
        let headers = try #require(configuration.httpAdditionalHeaders as? [String: String])
        #expect(headers == ["User-Agent": "Macintosh", "Accept-Language": "en", "Accept": "*/*"])
    }

    @Test func anAnswerHasASizeLimit() async throws {
        func bytes(_ count: Int) -> AsyncStream<UInt8> {
            AsyncStream { stream in
                for _ in 0..<count { stream.yield(0x61) }
                stream.finish()
            }
        }
        #expect(try await UpdateFetcher.collect(bytes(100), upTo: 100).count == 100)
        await #expect(throws: UpdateFetcher.Failure.self) { try await UpdateFetcher.collect(bytes(101), upTo: 100) }
    }

    private final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    /// The task is never started.
    @Test func followsOnlySafeRedirectionsAndGivesNoPassword() async throws {
        let first = try #require(URL(string: "https://feed.example.com/x"))
        let session = URLSession(configuration: UpdateFetcher.configuration())
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: first)
        let guardian = UpdateFetcher.Guardian(place: .feed(first)), store = UpdateFetcher.Guardian(place: .appStore(ids: [], country: "br"))
        let response = try #require(HTTPURLResponse(url: first, statusCode: 302, httpVersion: nil, headerFields: nil))
        func follows(_ guardian: UpdateFetcher.Guardian, _ to: String) async throws -> Bool {
            let request = URLRequest(url: try #require(URL(string: to)))
            return await guardian.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) != nil
        }
        #expect(try await follows(guardian, "https://other.example.com/x"))
        #expect(try await !follows(guardian, "http://feed.example.com/x"))
        #expect(try await !follows(guardian, "https://192.168.0.1/x"))
        #expect(try await !follows(store, "https://other.example.com/x"))

        let space = URLProtectionSpace(
            host: "feed.example.com", port: 443, protocol: "https", realm: nil, authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(
            protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: Sender())
        #expect(await guardian.urlSession(session, task: task, didReceive: challenge).0 == .cancelAuthenticationChallenge)
    }
}
