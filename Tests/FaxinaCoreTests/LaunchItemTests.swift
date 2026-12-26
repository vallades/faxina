import Foundation
import Testing

@testable import FaxinaCore

/// Stands in for `launchctl`: the real one is never asked.
private final class FakeLaunchd: @unchecked Sendable {
    private let lock = NSLock()
    private var current: LaunchControl.State
    private var asked: [String] = []
    var refuses: Set<String> = []
    /// Accepts and does not keep.
    var forgets = false
    /// What is loaded came from here, and not from the file of the person.
    var source: String?

    init(_ state: LaunchControl.State = .init()) { current = state }
    var state: LaunchControl.State { lock.withLock { current } }
    var calls: [String] { lock.withLock { asked } }

    var control: LaunchControl {
        @Sendable func note(_ what: String, _ argument: String) throws {
            try lock.withLock {
                asked.append(what + " " + (argument as NSString).lastPathComponent)
                if refuses.contains(what) { throw LaunchControl.Failure(status: 5) }
            }
        }
        return LaunchControl(
            stop: { label, _ in
                try note("stop", label)
                return self.lock.withLock {
                    self.current.running.remove(label)
                    return self.current.loaded.remove(label) != nil
                }
            },
            start: { try note("start", $1) },
            setEnabled: { label, isOn in
                try note(isOn ? "enable" : "disable", label)
                self.lock.withLock { if !self.forgets { self.current.overrides[label] = isOn } }
            }, source: { _ in self.source },
            state: {
                if self.refuses.contains("state"), !self.calls.isEmpty { throw LaunchControl.Failure(status: 5) }
                return self.state
            })
    }
}

private let mine = "home/Library/LaunchAgents/"

extension FileSandbox {
    fileprivate func job(_ relative: String, _ label: String, _ content: [String: Any] = [:]) throws {
        try folder((relative as NSString).deletingLastPathComponent)
        var plist: [String: Any] = ["Label": label, "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": true]
        plist.merge(content) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path(relative)))
    }

    fileprivate func items(
        _ launchd: FakeLaunchd = FakeLaunchd(), protected: [String] = [], blocked: Set<String> = []
    ) -> LaunchItemScanner {
        let blocked = Set(blocked.map(path))
        return LaunchItemScanner(
            config: config([], protected: protected), home: home, systemLibrary: URL(fileURLWithPath: path("system")),
            control: launchd.control, isBlocked: { blocked.contains($0) })
    }

    fileprivate func change(_ launchd: FakeLaunchd, history: HistoryStore? = nil, blocked: Set<String> = []) -> LaunchItemSwitch {
        LaunchItemSwitch(scanner: items(launchd, blocked: blocked), control: launchd.control, history: history ?? self.history)
    }
}

@Suite struct LaunchItemTests {
    @Test func readsWhatLaunchctlSays() {
        let state = LaunchControl.State(
            list: "PID\tStatus\tLabel\n123\t0\torg.example.a\n-\t78\torg.example.b\nlixo\n",
            disabled: "\tdisabled services = {\n\t\t\"org.example.a\" => enabled\n\t\t\"org.example.b\" => disabled\n"
                + "\t\t\"org.example.c\" => true\n\t\t\"x\" => outro\n\t}\n\tlogin item associations = {\n\t}\n")
        #expect(state.loaded == ["org.example.a", "org.example.b"] && state.running == ["org.example.a"])
        #expect(state.overrides == ["org.example.a": true, "org.example.b": false, "org.example.c": false])
    }

    @Test func saysWhatEachOneIs() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        try box.job(mine + "b.plist", "org.example.b", ["Disabled": true, "RunAtLoad": false, "StartInterval": 60])
        try box.job(mine + "gone.plist", "org.example.gone", ["Program": box.path("Applications/Gone.app/Contents/MacOS/x")])
        try box.job(mine + "script.plist", "org.example.script", ["ProgramArguments": ["/bin/sh", box.path("gone.sh")]])
        try box.job(mine + "disk.plist", "org.example.disk", ["Program": "/Volumes/Desconectado-\(UUID())/x"])
        try box.job(mine + "apple.plist", "com.apple.Something")
        try box.job(mine + "strange.plist", "gui/501/x")
        try box.job(mine + "ssh.plist", "com.openssh.ssh-agent")
        try box.job("system/LaunchAgents/all.plist", "org.example.all", ["Disabled": true])
        try box.job("system/LaunchDaemons/root.plist", "org.example.root")
        try box.job("system/LaunchDaemons/apple.plist", "com.apple.real")
        try box.job("system/LaunchDaemons/false.plist", "com.apple.false", ["Program": "/tmp/x"])
        try box.file(mine + "broken.plist", kilobytes: 1)
        try FileManager.default.createSymbolicLink(
            atPath: box.path(mine + "link.plist"), withDestinationPath: box.path(mine + "a.plist"))

        let launchd = FakeLaunchd(.init(overrides: ["org.example.a": false], loaded: ["org.example.b"], running: ["org.example.b"]))
        let scan = try box.items(launchd, blocked: [mine + "gone.plist"]).scan()
        let items = Dictionary(uniqueKeysWithValues: scan.items.map { (($0.path as NSString).lastPathComponent, $0) })
        #expect(items["a.plist"]?.isOn == false && items["a.plist"]?.start == .withTheMac && items["a.plist"]?.lock == .sharedLabel)
        #expect(items["b.plist"]?.isOn == false && items["b.plist"]?.isRunning == true && items["b.plist"]?.start == .fromTimeToTime)
        #expect(items["gone.plist"]?.isOrphan == true && items["gone.plist"]?.isBlocked == true && items["gone.plist"]?.isOn == true)
        #expect(items["script.plist"]?.isOrphan == true && items["script.plist"]?.program == box.path("gone.sh"))
        #expect(items["disk.plist"]?.isOrphan == false)
        #expect(items["apple.plist"].map(\.lock) == .systemLabel && items["ssh.plist"].map(\.lock) == .systemLabel && items["strange.plist"].map(\.lock) == .strangeLabel)
        #expect(items["all.plist"].map(\.lock) == .notMine && items["all.plist"]?.isOn == false && items["root.plist"]?.isOn == nil)
        #expect(items["false.plist"] != nil && scan.items.count == 11)
        #expect(scan.skipped.count == 2 && launchd.calls.isEmpty)
    }

    @Test func turnsOffAndOnAgain() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        let before = try Data(contentsOf: URL(fileURLWithPath: box.path(mine + "a.plist")))
        let launchd = FakeLaunchd(.init(loaded: ["org.example.a"], running: ["org.example.a"]))
        #expect(box.change(launchd).set(try box.items(launchd).scan().items[0], on: false) == .done)
        #expect(launchd.calls == ["disable org.example.a", "stop org.example.a"])
        let off = try box.items(launchd).scan().items[0]
        #expect(off.isOn == false && !off.isRunning)
        #expect(box.change(launchd).set(off, on: false) == .done && launchd.calls.count == 2)

        #expect(box.change(launchd).set(off, on: true) == .done)
        #expect(launchd.calls.suffix(2) == ["enable org.example.a", "start a.plist"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: box.path(mine + "a.plist"))) == before)
        let entries = HistoryStore.latestPerOperation(try box.history.entries())
        #expect(entries.map(\.action) == [.turnOn, .turnOff] && entries.allSatisfy { $0.outcome == .done })
    }

    @Test func onlyTouchesWhatIsOfThePerson() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "apple.plist", "com.apple.Something")
        try box.job(mine + "strange.plist", "gui/501/x")
        try box.job(mine + "one.plist", "org.example.same")
        try box.job("system/LaunchAgents/two.plist", "org.example.same")
        try box.job("system/LaunchDaemons/root.plist", "org.example.root")
        let launchd = FakeLaunchd()
        for var item in try box.items(launchd).scan().items {
            // Whatever the screen says.
            item.lock = nil
            item.place = .mine
            guard case .refused = box.change(launchd).set(item, on: false) else { return #expect(Bool(false)) }
        }
        #expect(launchd.calls.isEmpty && !FileManager.default.fileExists(atPath: box.history.fileURL.path))
    }

    /// By the label, turning one off turns off the other, also when it is not on screen.
    @Test func aLabelThatRepeatsOutOfSightIsLocked() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.same")
        func lock(_ protected: [String] = []) throws -> LaunchItem.Lock? {
            try #require(try box.items(protected: protected).scan().items.first { $0.path == box.path(mine + "a.plist") }).lock
        }
        #expect(try lock() == nil)
        try box.job("system/LaunchAgents/b.plist", "org.example.same")
        #expect(try lock() == .sharedLabel)
        #expect(try lock([box.path("system/LaunchAgents")]) == .sharedLabel)
        #expect(try lock([box.path("system/LaunchAgents/b.plist")]) == .sharedLabel)
        let files = FileManager.default, agents = box.path("system/LaunchAgents"), other = box.path("other")
        try files.moveItem(atPath: agents, toPath: other)
        #expect(try lock() == nil)
        // The folder is a link, and then the file.
        try files.createSymbolicLink(atPath: agents, withDestinationPath: other)
        #expect(try lock() == .sharedLabel)
        try files.removeItem(atPath: agents)
        try box.folder("system/LaunchAgents")
        try files.createSymbolicLink(atPath: agents + "/c.plist", withDestinationPath: other + "/b.plist")
        #expect(try lock() == .sharedLabel)
        // Nobody knows what it says.
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: other + "/b.plist")
        #expect(try lock() == .unsure)
        try files.removeItem(atPath: other + "/b.plist")
        #expect(try lock() == nil)
    }

    @Test func whatIsRunningFromAnotherPlaceStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        let launchd = FakeLaunchd()
        let item = try box.items(launchd).scan().items[0]
        launchd.source = "/Applications/Outro.app/Contents/Library/LaunchAgents/a.plist"
        guard case .refused = box.change(launchd).set(item, on: false) else { return #expect(Bool(false)) }
        #expect(launchd.calls.isEmpty)
        launchd.source = item.path
        #expect(box.change(launchd).set(item, on: false) == .done)
    }

    /// Off, but still there: with a schedule it would run again.
    @Test func whatIsOffAndLoadedStops() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        let launchd = FakeLaunchd(.init(overrides: ["org.example.a": false], loaded: ["org.example.a"]))
        #expect(box.change(launchd).set(try box.items(launchd).scan().items[0], on: false) == .done)
        #expect(launchd.calls.last == "stop org.example.a")
    }

    @Test func aFileThatChangedIsNotTheOneThatWasSeen() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        let launchd = FakeLaunchd()
        let seen = try box.items(launchd).scan().items[0]
        // Only what it does with it.
        try box.job(mine + "a.plist", "org.example.a", ["ProgramArguments": ["/usr/bin/true", "x"]])
        guard case .refused = box.change(launchd).set(seen, on: false) else { return #expect(Bool(false)) }
        try FileManager.default.removeItem(atPath: box.path(mine + "a.plist"))
        guard case .refused = box.change(launchd).set(seen, on: false) else { return #expect(Bool(false)) }
        #expect(launchd.calls.isEmpty)
    }

    @Test func withoutTheHistoryNothingChanges() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        try box.folder("broken.jsonl")
        let launchd = FakeLaunchd()
        let change = box.change(launchd, history: HistoryStore(fileURL: URL(fileURLWithPath: box.path("broken.jsonl"))))
        guard case .failed = change.set(try box.items(launchd).scan().items[0], on: false) else { return #expect(Bool(false)) }
        #expect(launchd.calls.isEmpty)
    }

    @Test func saysWhenMacOSRefuses() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.job(mine + "a.plist", "org.example.a")
        let launchd = FakeLaunchd(.init(loaded: ["org.example.a"], running: ["org.example.a"]))
        let item = try box.items(launchd).scan().items[0]
        launchd.refuses = ["stop"]
        guard case .later = box.change(launchd).set(item, on: false) else { return #expect(Bool(false)) }
        launchd.refuses = ["disable", "enable"]
        guard case .failed = box.change(launchd).set(try box.items(launchd).scan().items[0], on: true) else { return #expect(Bool(false)) }
        #expect(HistoryStore.latestPerOperation(try box.history.entries()).map(\.outcome) == [.failed, .done])
        // It changed, and macOS did not say so.
        launchd.refuses = ["state"]
        let another = FakeLaunchd()
        another.refuses = ["state"]
        guard case .later = box.change(another).set(item, on: false) else { return #expect(Bool(false)) }
        #expect(another.calls == ["disable org.example.a", "stop org.example.a"])
        launchd.refuses = []
        launchd.forgets = true
        guard case .failed = box.change(launchd).set(try box.items(launchd).scan().items[0], on: true) else { return #expect(Bool(false)) }
        // Turned off in the system settings: only there.
        guard case .refused = box.change(launchd, blocked: [mine + "a.plist"]).set(item, on: true) else { return #expect(Bool(false)) }
    }
}
