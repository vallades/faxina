import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var state = LaunchControl.State(loaded: ["org.example.a"], running: ["org.example.a"])
    private var count = 0
    var changes: Int { lock.withLock { count } }
    var control: LaunchControl {
        LaunchControl(
            stop: { label, _ in self.lock.withLock { self.count += 1; self.state.running.remove(label); return self.state.loaded.remove(label) != nil } },
            start: { _, _ in self.lock.withLock { self.count += 1 } },
            setEnabled: { label, isOn in self.lock.withLock { self.count += 1; self.state.overrides[label] = isOn } },
            source: { _ in nil }, state: { self.lock.withLock { self.state } })
    }
}

@MainActor @Suite struct LaunchItemsModelTests {
    @Test func turningOffAsksFirst() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file(
            "home/Library/LaunchAgents/a.plist",
            "<plist version=\"1.0\"><dict><key>Label</key><string>org.example.a</string><key>Program</key><string>/usr/bin/true</string></dict></plist>")
        let calls = Calls()
        var environment = box.environment
        environment.agents = calls.control
        let model = LaunchItemsModel(environment: environment)
        await model.read()
        let item = try #require(model.items(.mine).first)
        #expect(item.isOn == true && item.isRunning && model.canSwitch(item))
        await model.toggle(item, on: false)
        #expect(model.asking == item && calls.changes == 0)
        // The alert clears the question before the button acts.
        model.asking = nil
        #expect(calls.changes == 0)
        await model.turnOff(item)
        #expect(calls.changes == 2 && model.errorMessage == nil && model.items(.mine).first?.isOn == false)
        await model.toggle(try #require(model.items(.mine).first), on: true)
        #expect(model.asking == nil && model.items(.mine).first?.isOn == true)
    }
}
