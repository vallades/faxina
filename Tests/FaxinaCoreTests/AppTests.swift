import Foundation
import Testing

@testable import FaxinaCore

private let library = "home/Library/"
private let studio = "org.example.studio"
private let studioApp = "Applications/Studio.app"

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

extension LaunchControl {
    /// Asks nothing of macOS.
    static func fake(
        stop: @escaping @Sendable (String, String) throws -> Bool = { _, _ in true },
        start: @escaping @Sendable (String, String) throws -> Void = { _, _ in }
    ) -> LaunchControl {
        LaunchControl(stop: stop, start: start, setEnabled: { _, _ in }, source: { _ in nil }, state: { .init() })
    }
}

extension FileSandbox {
    fileprivate func plist(_ relative: String, _ content: [String: Any]) throws {
        try folder((relative as NSString).deletingLastPathComponent)
        try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path(relative)))
    }

    fileprivate func app(_ place: String, id: String, name: String? = nil) throws {
        var info = ["CFBundleIdentifier": id, "CFBundleExecutable": "main", "CFBundleShortVersionString": "1.2"]
        info["CFBundleName"] = name
        try plist(place + "/Contents/Info.plist", info)
        try file(place + "/Contents/MacOS/main", kilobytes: 50)
    }

    fileprivate func agent(_ relative: String, label: String, program: String) throws {
        try plist(relative, ["Label": label, "ProgramArguments": [program, "--quiet"]])
    }

    /// Signed on this Mac only, with the right to use `groups`.
    fileprivate func sign(_ place: String, groups: [String]) throws {
        try FileManager.default.removeItem(atPath: path(place + "/Contents/MacOS/main"))
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: path(place + "/Contents/MacOS/main"))
        let rights = "rights-\(UUID().uuidString).plist"
        try plist(rights, ["com.apple.security.application-groups": groups])
        let result = try ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--force", "--sign", "-", "--entitlements", path(rights), path(place)],
            environment: ["PATH": "/usr/bin:/bin"], timeout: 60)
        try #require(result.status == 0)
    }

    /// Two apps of the same maker, whose identifiers start alike, each with everything
    /// an app may leave.
    fileprivate func fill() throws {
        for (name, id) in [("Studio", studio), ("Studio Pro", studio + ".pro"), ("Studi", "org.example.studi")] {
            try app("Applications/\(name).app", id: id)
            for place in ["Application Support", "Caches", "HTTPStorages", "WebKit", "Logs", "Application Scripts", "Containers"] {
                try file(library + "\(place)/\(id)/inside/data")
            }
            try file(library + "Saved Application State/\(id).savedState/data")
            for place in ["Preferences/\(id).plist", "HTTPStorages/\(id).binarycookies"] { try file(library + place, kilobytes: 4) }
            try file(library + "Preferences/ByHost/\(id).\(UUID().uuidString).plist", kilobytes: 4)
            try file(library + "Application Support/\(name)/project")
            try agent(library + "LaunchAgents/\(id).helper.plist", label: id + ".helper",
                program: path("Applications/\(name).app/Contents/MacOS/main"))
        }
        try file(library + "Application Support/org.example.other/data")
        try file("home/Documents/Studio/work.txt")
    }

    fileprivate func apps(
        protected: [String] = [], copies: @escaping @Sendable (String) -> [String] = { _ in [] }, access: Bool = true
    ) -> AppScanner {
        AppScanner(
            config: config([], protected: protected), home: home,
            applications: [URL(fileURLWithPath: path("Applications"))],
            systemLibrary: URL(fileURLWithPath: path("system")), caskrooms: [URL(fileURLWithPath: path("Caskroom"))],
            copies: copies, ownID: "org.faxina.app", hasFullAccess: { access })
    }

    fileprivate func uninstaller(
        protected: [String] = [], history: HistoryStore? = nil, running: @escaping @Sendable (String) -> Bool = { _ in false },
        agents: LaunchControl = .fake(),
        copies: @escaping @Sendable (String) -> [String] = { _ in [] },
        beforeTrash: @escaping @Sendable (URL) throws -> Void = { _ in },
        willMove: @escaping @Sendable (String) -> Void = { _ in }
    ) -> AppUninstaller {
        let trash = path("trash")
        return AppUninstaller(
            config: config([], protected: protected), scanner: apps(protected: protected, copies: copies),
            history: history ?? self.history,
            trash: { url in
                try beforeTrash(url)
                let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }, inUse: InUseGuard(), isRunning: running, agents: agents, patience: .seconds(1), willMove: willMove)
    }

    fileprivate func item(_ place: String = studioApp, _ scanner: AppScanner? = nil) throws -> AppItem {
        try #require(try (scanner ?? apps()).scan().items.first { $0.app.path == path(place) })
    }

    fileprivate func choice(_ item: AppItem, all: Bool = false) -> UninstallChoice {
        UninstallChoice(app: item.app, leftovers: Set(item.leftovers.filter { all || $0.isCertain }.map(\.path)))
    }

    fileprivate func relative(_ paths: [String]) -> [String] { paths.map { String($0.dropFirst(base.count + 1)) }.sorted() }

    /// Every file and folder, but the Trash and the history.
    fileprivate func everything() throws -> Set<String> {
        Set(try #require(FileManager.default.enumerator(atPath: base)).compactMap { $0 as? String }
            .filter { !$0.hasPrefix("trash") && !$0.hasPrefix("history") })
    }
}

@Suite struct AppScannerTests {
    @Test func listsAppsButNotApplesNorItself() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.app("Applications/Maçã.app", id: "com.apple.Thing")
        try box.app("Applications/Faxina.app", id: "org.faxina.app")
        try box.app("Applications/Suite/Inner.app", id: "org.example.inner")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("Applications/Link.app"), withDestinationPath: box.path(studioApp))
        let result = try box.apps().scan()
        #expect(
            box.relative(result.items.map(\.app.path)) == [
                "Applications/Studi.app", "Applications/Studio Pro.app", studioApp, "Applications/Suite/Inner.app",
            ])
        #expect(result.items.allSatisfy { $0.app.version == "1.2" && $0.size > 0 && $0.app.block == nil && !$0.app.needsFinder })
        #expect(!result.isLimited)
    }

    @Test func onlyTheExactIdentifierIsCertain() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try box.item()
        let certain = item.leftovers.filter(\.isCertain)
        #expect(certain.count == 12 && item.kept.isEmpty)
        #expect(certain.allSatisfy { !$0.path.contains(".pro") && $0.path.contains(studio) && $0.size > 0 })
        #expect(certain.filter { $0.kind == .agent }.map(\.label) == [studio + ".helper"])
        #expect(
            box.relative(item.leftovers.filter { !$0.isCertain }.map(\.path)) == [library + "Application Support/Studio"])
    }

    @Test func withoutTheAccessContainersAreNotLookedAt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let result = try box.apps(access: false).scan()
        #expect(result.isLimited)
        #expect(!result.items.flatMap(\.leftovers).contains { [.container, .group].contains($0.kind) })
    }

    @Test func extensionsCountOnlyWithTheIdentifierOfTheApp() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        try box.app(studioApp + "/Contents/PlugIns/Share.appex", id: studio + ".share")
        try box.app(studioApp + "/Contents/Frameworks/Helper.app", id: "org.shared.helper")
        try box.file(library + "Containers/\(studio).share/data")
        try box.file(library + "Caches/org.shared.helper/data")
        #expect(box.relative(try box.item().leftovers.map(\.path)) == [library + "Containers/\(studio).share"])
    }

    @Test func whatAnotherAppHasInsideStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        for app in [studioApp, "Applications/Outro.app"] { try box.app(app + "/Contents/Helpers/Sync.app", id: studio + ".sync") }
        try box.app("Applications/Outro.app", id: "org.example.outro")
        try box.file(library + "Containers/\(studio).sync/data")
        #expect(try box.item().leftovers.isEmpty)
        try FileManager.default.removeItem(atPath: box.path("Applications/Outro.app/Contents/Helpers"))
        #expect(try box.item().leftovers.count == 1)
        try box.app("Applications/Outro.app/Contents/Resources/Sync.app", id: studio + ".sync")
        #expect(try box.item().leftovers.isEmpty)
    }

    /// An agent is stopped by its label, which is whatever its file says.
    @Test func onlyAnAgentOfItsOwnGoesAlong() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        let main = box.path(studioApp + "/Contents/MacOS/main"), folder = library + "LaunchAgents/"
        try box.agent(folder + "good.plist", label: "org.example.good", program: main)
        try box.agent(folder + "apple.plist", label: "com.apple.Finder", program: main)
        try box.agent(folder + "ssh.plist", label: "com.openssh.ssh-agent", program: main)
        try box.agent(folder + "same.plist", label: "org.example.same", program: main)
        try box.agent("system/LaunchAgents/same.plist", label: "org.example.same", program: "/opt/x")
        try box.agent(folder + "\(studio).open.plist", label: "x", program: "/usr/bin/open")
        try box.plist(folder + "mention.plist", ["Label": "y", "ProgramArguments": ["/usr/bin/open", "-a", "Studio.app"]])
        try box.agent(folder + "other.plist", label: "z", program: "/opt/x")
        try box.plist(folder + "program.plist", ["Label": "w", "Program": box.path(library + "Application Support/\(studio)/helper")])
        let item = try box.item()
        #expect(box.relative(item.leftovers.map(\.path)) == [folder + "good.plist"])
        #expect(
            box.relative(item.kept.map(\.path))
                == ["apple", "mention", studio + ".open", "program", "same", "ssh"].map { folder + $0 + ".plist" })
        #expect(["", "a b", "a/b", "a\nb"].allSatisfy { !LaunchControl.Job.isLabel($0) })
        #expect(LaunchControl.file(inAnswer: "gui/501/x = {\n\tactive count = 1\n\tpath = /a/b c.plist\n\t\tpath = /z\n") == "/a/b c.plist")
        #expect(LaunchControl.file(inAnswer: "x = {\n\tpath = (submitted by x)\n") == nil)
    }

    @Test func whatCannotBeReadWholeStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        try box.file(library + "Caches/\(studio)/closed/data")
        let closed = box.path(library + "Caches/\(studio)/closed")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        let item = try box.item()
        #expect(item.leftovers.isEmpty && item.kept.count == 1)
    }

    @Test func anAppThatIsNotOfThePersonNeedsTheFinder() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        let app = box.path(studioApp)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app) }
        let item = try box.item()
        #expect(item.app.needsFinder && item.app.block == nil)
        let review = try box.uninstaller().review([box.choice(item)])
        #expect(review.items.isEmpty && review.refused[0].reason.contains("Finder"))
    }

    @Test func whatIsNotOfferedIsNotOfferedAfterLeavingEither() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        var app = try box.item().app
        try FileManager.default.removeItem(atPath: box.path(studioApp))
        app.bundleID = "com.apple.Something"
        app.ids = [app.bundleID]
        try box.file(library + "Caches/com.apple.Something/data")
        #expect(try box.apps().refresh(app) == nil)
    }

    @Test func anotherCopyKeepsEverything() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.app("Applications/Old/Studio.app", id: studio.uppercased())
        var item = try box.item()
        // The agent runs this very copy.
        #expect(item.leftovers.map(\.kind) == [.agent])
        #expect(item.kept.contains { $0.reason.contains("também usa os dados") })
        try FileManager.default.removeItem(atPath: box.path("Applications/Old"))
        item = try box.item(studioApp, box.apps(copies: { $0 == studio ? ["/Volumes/Disco/Studio.app"] : [] }))
        #expect(!item.leftovers.contains { $0.kind == .data && $0.isCertain })
        // The app itself, something in it and what is in the Trash are no other copy.
        let same = [box.path(studioApp), box.path(studioApp + "/Contents/x.app"), box.path("home/.Trash/Studio.app")]
        item = try box.item(studioApp, box.apps(copies: { _ in same }))
        #expect(item.leftovers.contains { $0.kind == .data && $0.isCertain })
    }

    @Test func sharedGroupsStay() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        try box.app("Applications/Outro.app", id: "org.example.outro")
        try box.sign(studioApp, groups: ["TEAM.shared", "TEAM.maker", "group.\(studio)", "group.com.apple.notes", "../x.y"])
        try box.sign("Applications/Outro.app", groups: ["team.shared"])
        for group in ["TEAM.shared", "TEAM.maker", "group.\(studio)", "group.com.apple.notes"] {
            try box.file(library + "Group Containers/\(group)/data")
        }
        let item = try box.item()
        let folder = library + "Group Containers/"
        // Whoever else uses a group may not be in sight, so none comes chosen.
        #expect(item.leftovers.allSatisfy { !$0.isCertain })
        #expect(box.relative(item.leftovers.map(\.path)) == [folder + "TEAM.maker", folder + "group.\(studio)"])
        #expect(box.relative(item.kept.map(\.path)) == [folder + "TEAM.shared"])
    }

    @Test func aNameThatOthersHaveStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio, name: "Estúdio")
        try box.app("Applications/Outro.app", id: "org.example.outro", name: "STUDIO")
        try box.file(library + "Application Support/Studio/data")
        try box.file(library + "Logs/Estúdio/data")
        let item = try box.item()
        #expect(box.relative(item.leftovers.map(\.path)) == [library + "Logs/Estúdio"])
        #expect(box.relative(item.kept.map(\.path)) == [library + "Application Support/Studio"])
    }

    @Test func linksAndProtectedFoldersStay() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        try box.file("home/Documents/real/data")
        try box.folder(library + "Caches")
        try FileManager.default.createSymbolicLink(
            atPath: box.path(library + "Caches/\(studio)"), withDestinationPath: box.path("home/Documents/real"))
        try box.file(library + "Application Support/\(studio)/keep/data")
        let item = try box.item(studioApp, box.apps(protected: [library + "Application Support/\(studio)/keep"]))
        #expect(item.leftovers.isEmpty && item.kept.count == 2)
        let hidden = try box.apps(protected: ["Applications"]).scan()
        #expect(hidden.items.isEmpty && hidden.isProtected)
        #expect(try !box.apps().scan().isProtected)
    }

    @Test func strangeIdentifiersNameNothing() throws {
        for id in ["", ".", "..", "a..b", ".a.b", "a.b.", "a/b.c", "../x.y", "nodot", "a b.c", "a.b\u{0}", "é.b"] {
            #expect(!AppCatalog.isIdentifier(id), "\(id)")
        }
        #expect(AppCatalog.isIdentifier("org.example.My-App_2"))
        #expect(!["..", "ab", "a/b", ".abc", "a:bc", "MobileSync", "com.apple.sharedfilelist"].contains(where: AppCatalog.isName))
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: "../../Documents")
        try box.file("home/Documents/data")
        let item = try box.item()
        #expect(item.app.block == .strangeID && item.leftovers.isEmpty)
        #expect(try box.uninstaller().review([box.choice(item)]).items.isEmpty)
    }

    @Test func whatPutsPartsInTheSystemIsLeftToItsMaker() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        for name in ["Driver", "Service", "Tool", "Named", "Label", "Daemons", "Services", "Plain"] { try box.app("Applications/\(name).app", id: "org.example.\(name)") }
        try box.folder("Applications/Driver.app/Contents/Library/SystemExtensions/x.systemextension")
        try box.agent("system/LaunchDaemons/x.plist", label: "x", program: box.path("Applications/Service.app/Contents/MacOS/main"))
        try box.file("system/PrivilegedHelperTools/org.example.tool.helper")
        // Not even a property list, and one that runs something else.
        try box.file("system/LaunchDaemons/org.example.Named.helper.plist", kilobytes: 1)
        try box.agent("system/LaunchAgents/y.plist", label: "org.example.label", program: "/opt/x")
        try box.folder("Applications/Daemons.app/Contents/Library/LaunchDaemons/x")
        try box.folder("Applications/Services.app/Contents/Library/LaunchServices/x")
        let items = try box.apps().scan().items
        #expect(items.filter { $0.app.block == nil }.map(\.app.name) == ["Plain"])
        let review = try box.uninstaller().review(items.map { box.choice($0) })
        #expect(review.items.map(\.app.name) == ["Plain"] && review.refused.count == 7)
    }

    @Test func saysWhatHomebrewCallsIt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        for cask in ["studio", "$(rm)"] {
            try box.folder("Caskroom/\(cask)/1.2")
            try FileManager.default.createSymbolicLink(
                atPath: box.path("Caskroom/\(cask)/1.2/Studio.app"), withDestinationPath: box.path(studioApp))
        }
        #expect(try box.item().app.cask == "studio")
        #expect(!["", "-x", ".x", "a b", "a;b", "A"].contains(where: AppCatalog.isCask))
    }
}

@Suite struct AppUninstallerTests {
    /// The goal of the roadmap: nothing of the app stays, nothing of the others goes.
    @Test func takesTheAppAndNothingOfTheOthers() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let before = try box.everything()
        let item = try box.item()
        let uninstaller = box.uninstaller()
        let review = try uninstaller.review([box.choice(item, all: true)])
        #expect(review.refused.isEmpty && review.count == 14 && review.size > 0)
        #expect(try box.everything() == before)

        let results = uninstaller.apply(review)
        #expect(results.failure == nil && results.rows.count == 14 && results.rows.first?.isApp == true)
        #expect(results.rows.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        let gone = [studioApp] + box.relative(item.leftovers.map(\.path))
        let expected = before.filter { path in !gone.contains { path == $0 || path.hasPrefix($0 + "/") } }
        #expect(try box.everything() == expected)
        // Everything can be brought back.
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.path("trash")).count == 14)
        let entries = HistoryStore.latestPerOperation(try box.history.entries())
        #expect(entries.count == 14 && entries.allSatisfy { $0.outcome == .trashed && $0.action == .trash && $0.trashPath != nil })
    }

    @Test func onlyWhatWasChosenGoes() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try box.item()
        let cache = box.path(library + "Caches/\(studio)")
        let review = try box.uninstaller().review([
            // The second one is not a leftover of it.
            UninstallChoice(app: item.app, leftovers: [cache, box.path("home/Documents/Studio")])
        ])
        #expect(review.items[0].leftovers.map(\.path) == [cache] && review.refused.count == 1)
        _ = box.uninstaller().apply(review)
        #expect(!box.exists(studioApp) && !box.exists(library + "Caches/\(studio)"))
        #expect(box.exists(library + "Application Support/\(studio)") && box.exists("home/Documents/Studio/work.txt"))
    }

    @Test func anOpenAppStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try box.item()
        let review = try box.uninstaller().review([box.choice(item)])
        #expect(try box.uninstaller(running: { $0 == studio }).review([box.choice(item)]).items.isEmpty)

        let before = try box.everything()
        // Opened between the question and the answer, and then at the last moment.
        var results = box.uninstaller(running: { $0 == studio }).apply(review)
        #expect(results.rows.count == 13 && results.rows.allSatisfy { if case .refused = $0.outcome { true } else { false } })
        let isOpen = Box(false)
        results = box.uninstaller(running: { _ in isOpen.value }, willMove: { _ in isOpen.value = true }).apply(review)
        #expect(results.rows.allSatisfy { if case .refused = $0.outcome { true } else { false } })
        #expect(try box.everything() == before)
    }

    /// Something of the app that macOS does not count as an app.
    @Test func aRunningPartStopsIt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.app(studioApp, id: studio)
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", box.path(studioApp + "/Contents/MacOS/main")]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }
        let limit = Date() + 10
        while try InUseGuard().snapshot().users(of: box.path(studioApp), project: box.path(studioApp)).isEmpty {
            try #require(Date() < limit)
        }
        let review = try box.uninstaller().review([box.choice(try box.item())])
        #expect(review.items.isEmpty && review.refused[0].reason.contains("tail"))
    }

    @Test func leftoversWaitForTheAppToLeave() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let calls = Box<[String]>([])
        let agents = LaunchControl.fake(
            stop: { label, _ in calls.value.append("stop " + label); return true }, start: { calls.value.append("start \($0) " + ($1 as NSString).lastPathComponent) })
        struct Denied: Error {}
        let uninstaller = box.uninstaller(agents: agents, beforeTrash: { if $0.pathExtension == "app" { throw Denied() } })
        let before = try box.everything()
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        guard case .failed = results.rows[0].outcome else { return #expect(Bool(false)) }
        #expect(results.rows.dropFirst().allSatisfy { if case .refused = $0.outcome { true } else { false } })
        #expect(try box.everything() == before)
        // It goes on as it was.
        #expect(calls.value == ["stop \(studio).helper", "start \(studio).helper \(studio).helper.plist"])
    }

    @Test func anAgentThatDoesNotStopKeepsTheApp() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        // It may have stopped before failing, so it is started again.
        let started = Box<[String]>([])
        let uninstaller = box.uninstaller(
            agents: LaunchControl.fake(
                stop: { _, _ in throw LaunchControl.Failure(status: 5) },
                start: { label, _ in
                    started.value.append(label)
                    throw LaunchControl.Failure(status: 5)
                }))
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        #expect(results.rows.allSatisfy { if case .refused = $0.outcome { true } else { false } } && box.exists(studioApp))
        #expect(started.value == [studio + ".helper"] && results.notes.count == 1)
    }

    @Test func aSwapAfterTheQuestionIsNoticed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.file("home/Documents/real/data")
        let data = box.path(library + "Application Support/\(studio)")
        let plist = box.path(library + "Preferences/\(studio).plist")
        let real = box.path("home/Documents/real")
        let uninstaller = box.uninstaller(willMove: { path in
            let files = FileManager.default
            guard [data, plist].contains(path) else { return }
            try? files.moveItem(atPath: path, toPath: path + ".old")
            if path == data {
                try? files.createSymbolicLink(atPath: path, withDestinationPath: real)
            } else {
                try? files.copyItem(atPath: path + ".old", toPath: path)
            }
        })
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        let kept = results.rows.filter { if case .failed = $0.outcome { true } else { false } }
        #expect(Set(kept.map(\.path)) == [data, plist])
        #expect(box.exists("home/Documents/real/data") && FileManager.default.fileExists(atPath: data + ".old/inside/data"))
    }

    @Test func aProtectionAddedMeanwhileCounts() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let review = try box.uninstaller().review([box.choice(try box.item())])
        let folder = library + "Application Support/\(studio)"
        _ = box.uninstaller(protected: [folder + "/inside"]).apply(review)
        #expect(box.exists(folder + "/inside/data") && !box.exists(studioApp))
        #expect(!box.exists(library + "Caches/\(studio)"))
    }

    @Test func withoutTheHistoryNothingMoves() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.folder("broken.jsonl")
        let before = try box.everything()
        let uninstaller = box.uninstaller(history: HistoryStore(fileURL: URL(fileURLWithPath: box.path("broken.jsonl"))))
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        #expect(results.failure != nil && results.rows.isEmpty)
        #expect(try box.everything() == before)
    }

    /// Taken to the Trash by hand, because the Finder can ask for the password.
    @Test func leftoversOfAnAppAlreadyGone() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try box.item()
        try box.folder("home/.Trash")
        try FileManager.default.moveItem(atPath: item.app.path, toPath: box.path("home/.Trash/Studio.app"))
        let now = try #require(try box.apps().refresh(item.app))
        #expect(now.isGone && now.leftovers.count == item.leftovers.count)
        let stopped = Box<[String]>([])
        let uninstaller = box.uninstaller(agents: .fake(stop: { label, _ in stopped.value.append(label); return true }, start: { _, _ in }))
        let results = uninstaller.apply(try uninstaller.review([box.choice(now)]))
        #expect(results.rows.count == 12 && results.rows.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(Set(stopped.value) == [studio + ".helper"])
        #expect(box.exists(library + "Caches/\(studio).pro") && !box.exists(library + "Caches/\(studio)"))
        #expect(try box.apps().refresh(try box.item("Applications/Studio Pro.app").app) != nil)
    }

    private func isRefused(_ row: UninstallRow) -> Bool { if case .refused = row.outcome { true } else { false } }
    private func isTrashed(_ row: UninstallRow) -> Bool { if case .trashed = row.outcome { true } else { false } }

    /// The leftovers of an app that is there are not leftovers.
    @Test func anAppThatIsBackKeepsItsData() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try box.item()
        // Put back by an update right after leaving.
        let app = item.app.path, data = box.path(library + "Application Support/\(studio)")
        let review = try box.uninstaller().review([box.choice(item)])
        var results = box.uninstaller(willMove: { path in
            guard path == data else { return }
            try? FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        }).apply(review)
        #expect(results.rows.first.map(isTrashed) == true && results.rows.count == 13)
        // The first one was already on its way.
        #expect(results.rows.dropFirst(2).allSatisfy(isRefused))

        // Installed again while the question was on screen.
        try FileManager.default.removeItem(atPath: app)
        let gone = try box.uninstaller().review([box.choice(try #require(try box.apps().refresh(item.app)))])
        #expect(gone.items[0].isGone)
        try box.app(studioApp, id: studio)
        let before = try box.everything()
        results = box.uninstaller().apply(gone)
        #expect(!results.rows.isEmpty && results.rows.allSatisfy(isRefused))
        #expect(try box.everything() == before)
    }

    @Test func everythingIsAskedAgainBeforeActing() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let calls = Box<[String]>([])
        let agents = LaunchControl.fake(stop: { label, _ in calls.value.append(label); return true }, start: { _, _ in })
        let review = try box.uninstaller().review([box.choice(try box.item())])

        // A service of the system shows up while the question is on screen.
        try box.agent("system/LaunchDaemons/x.plist", label: "x", program: box.path(studioApp + "/Contents/MacOS/main"))
        var before = try box.everything()
        #expect(box.uninstaller(agents: agents).apply(review).rows.allSatisfy(isRefused))
        #expect(try box.everything() == before && calls.value.isEmpty)
        try FileManager.default.removeItem(atPath: box.path("system/LaunchDaemons/x.plist"))

        // The agent is another one by now, with the same label.
        try box.agent(library + "LaunchAgents/\(studio).helper.plist", label: studio + ".helper", program: "/opt/x")
        before = try box.everything()
        #expect(box.uninstaller(agents: agents).apply(review).rows.allSatisfy(isRefused))
        #expect(try box.everything() == before && calls.value.isEmpty)
    }

    /// Nothing stops for an app or an agent that is not the one on screen.
    @Test func nothingStopsForWhatChanged() throws {
        for changesApp in [true, false] {
            let box = try FileSandbox()
            defer { box.remove() }
            try box.fill()
            let calls = Box(0)
            let uninstaller = box.uninstaller(agents: .fake(stop: { _, _ in calls.value += 1; return true }))
            let review = try uninstaller.review([box.choice(try box.item())])
            if changesApp {
                try FileManager.default.moveItem(atPath: box.path(studioApp), toPath: box.path("old"))
                try box.app(studioApp, id: studio)
            } else {
                // Same label, still inside the app.
                try box.agent(
                    library + "LaunchAgents/\(studio).helper.plist", label: studio + ".helper",
                    program: box.path(studioApp + "/Contents/MacOS/other"))
            }
            let before = try box.everything()
            #expect(uninstaller.apply(review).rows.allSatisfy(isRefused) && calls.value == 0, "\(changesApp)")
            #expect(try box.everything() == before)
        }
    }

    /// What it writes until it ends does not keep its folders here.
    @Test func whatAnAgentWritesWhenItStopsGoesToo() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let last = box.path(library + "Caches/\(studio)/last"), preferences = box.path(library + "Preferences/\(studio).plist")
        let uninstaller = box.uninstaller(
            agents: .fake(stop: { _, _ in
                try Data("fim".utf8).write(to: URL(fileURLWithPath: last))
                // Another file in its place, as macOS writes it.
                try Data("fim".utf8).write(to: URL(fileURLWithPath: preferences), options: .atomic)
                return true
            }))
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        #expect(results.rows.count == 13 && results.rows.allSatisfy(isTrashed) && results.notes.isEmpty)
    }

    /// It may be work of the person, saved with the question on screen.
    @Test func workSavedWhileAskingStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let uninstaller = box.uninstaller()
        let review = try uninstaller.review([box.choice(try box.item())])
        let data = library + "Application Support/\(studio)"
        try box.file(data + "/novo-projeto")
        let results = uninstaller.apply(review)
        #expect(results.rows.filter(isRefused).map(\.path) == [box.path(data)] && box.exists(data + "/novo-projeto"))
    }

    /// An update puts the app back, as another folder: its agent has to be running.
    @Test func theAgentStartsAgainForTheAppThatCameBack() throws {
        for whileStopping in [true, false] {
            let box = try FileSandbox()
            defer { box.remove() }
            try box.fill()
            let started = Box<[String]>([])
            let app = box.path(studioApp), agent = box.path(library + "LaunchAgents/\(studio).helper.plist")
            let replace: @Sendable () -> Void = {
                try? FileManager.default.removeItem(atPath: app)
                try? FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
            }
            let uninstaller = box.uninstaller(
                agents: .fake(
                    stop: { _, _ in
                        if whileStopping { replace() }
                        return true
                    }, start: { label, _ in started.value.append(label) }),
                willMove: { if !whileStopping, $0 != app { replace() } })
            let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
            #expect(started.value == [studio + ".helper"] && results.notes.isEmpty, "\(whileStopping)")
            #expect(FileManager.default.fileExists(atPath: agent) && box.exists(studioApp))
        }
    }

    @Test func withTheAppGoneTheAgentStopsBeforeTheRest() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        var item = try box.item()
        try FileManager.default.removeItem(atPath: box.path(studioApp))
        item = try #require(try box.apps().refresh(item.app))
        let order = Box<[String]>([])
        let uninstaller = box.uninstaller(
            agents: .fake(stop: { _, _ in order.value.append("stop"); return order.value.count == 1 }, start: { _, _ in order.value.append("start") }),
            willMove: { _ in order.value.append("move") })
        let results = uninstaller.apply(try uninstaller.review([box.choice(item)]))
        #expect(results.rows.count == 12 && results.rows.allSatisfy(isTrashed) && order.value.first == "stop" && !order.value.contains("start"))
    }

    @Test func anAgentStartsAgainOnlyIfItWasRunningAndTheAppStayed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        struct Denied: Error {}
        let started = Box(0)
        // It was not running.
        var uninstaller = box.uninstaller(
            agents: .fake(stop: { _, _ in false }, start: { _, _ in started.value += 1 }), beforeTrash: { _ in throw Denied() })
        _ = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        #expect(started.value == 0 && box.exists(studioApp))
        // The app left, and then the history failed.
        let log = box.history.fileURL
        uninstaller = box.uninstaller(
            agents: .fake(stop: { _, _ in true }, start: { _, _ in started.value += 1 }),
            beforeTrash: { _ in
                try FileManager.default.removeItem(at: log)
                try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
            })
        let results = uninstaller.apply(try uninstaller.review([box.choice(try box.item())]))
        #expect(results.failure != nil && results.rows.map(\.isApp) == [true] && !box.exists(studioApp) && started.value == 0)
        #expect(box.exists(library + "Caches/\(studio)"))
    }

    @Test func whatIsOpenAtTheLastMomentStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let review = try box.uninstaller().review([box.choice(try box.item())])
        func open(_ relative: String) throws -> Process {
            let tail = Process()
            tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
            tail.arguments = ["-f", box.path(relative)]
            tail.standardOutput = FileHandle.nullDevice
            try tail.run()
            let limit = Date() + 10
            while try InUseGuard().snapshot().users(of: box.path(relative), project: box.path(relative)).isEmpty {
                try #require(Date() < limit)
            }
            return tail
        }
        let app = try open(studioApp + "/Contents/MacOS/main")
        #expect(box.uninstaller().apply(review).rows.allSatisfy(isRefused) && box.exists(studioApp))
        app.terminate()
        app.waitUntilExit()
        let cache = try open(library + "Caches/\(studio)/inside/data")
        defer { cache.terminate() }
        let results = box.uninstaller().apply(review)
        #expect(results.rows.filter(isRefused).map(\.path) == [box.path(library + "Caches/\(studio)")] && !box.exists(studioApp))
    }

    @Test func stoppingIsNotAFailure() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let task = Box<Task<UninstallResults, Never>?>(nil)
        let uninstaller = box.uninstaller(beforeTrash: { _ in task.value?.cancel() })
        let review = try uninstaller.review([box.choice(try box.item())])
        task.value = Task.detached {
            while task.value == nil { await Task.yield() }
            return uninstaller.apply(review)
        }
        let results = await task.value!.value
        #expect(results.failure == nil && results.rows.count == 1 && results.rows.allSatisfy(isTrashed))
        #expect(box.exists(library + "Caches/\(studio)"))
    }

    @Test func aLockedFileOrAnotherOneArrivingIsTold() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Docs/a.plist"), other = try box.file("home/Docs/b.plist")
        let seen = try PathGuard.identity(of: URL(fileURLWithPath: path))
        let swaps = Remover(trash: { _ in URL(fileURLWithPath: other) })
        #expect(throws: RemoverError.self) { try swaps.moveFileToTrash(path, expecting: seen) }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        let asked = Box(false)
        let locked = try PathGuard.identity(of: URL(fileURLWithPath: path))
        let remover = Remover(trash: { asked.value = true; return $0 })
        #expect(throws: RemoverError.self) { try remover.moveFileToTrash(path, expecting: locked) }
        #expect(!asked.value)
    }

    @Test func aFileOnlyMovesAsItWasSeen() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Docs/a.plist")
        let trash = box.path("trash")
        let remover = Remover(trash: { url in
            let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        let seen = try PathGuard.identity(of: URL(fileURLWithPath: path))
        try Data("outro".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: RemoverError.changed(path)) { try remover.moveFileToTrash(path, expecting: seen) }
        let link = box.path("home/Docs/link")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        let now = try PathGuard.identity(of: URL(fileURLWithPath: link))
        #expect(throws: RemoverError.symbolicLink(link)) { try remover.moveFileToTrash(link, expecting: now) }
        #expect(throws: (any Error).self) { try remover.moveFileToTrash(box.path("home/Docs/../Docs/a.plist"), expecting: now) }
        #expect(box.exists("home/Docs/a.plist"))
        #expect(try remover.moveFileToTrash(path, expecting: PathGuard.identity(of: URL(fileURLWithPath: path))) != nil)
        #expect(!box.exists("home/Docs/a.plist"))
    }
}
