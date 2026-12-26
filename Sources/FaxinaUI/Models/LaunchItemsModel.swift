import AppKit
import FaxinaCore
import Foundation
import Observation
import ServiceManagement

/// What starts with the Mac. It turns the person's own agents on and off, and only that.
@MainActor @Observable
public final class LaunchItemsModel {
    private(set) var found: LaunchItemScan?
    /// Being turned on or off.
    private(set) var changing: String?
    /// Waiting for the answer: turning off also stops what is running.
    var asking: LaunchItem?
    var errorMessage: String?
    /// Something that worked, but not as expected.
    private(set) var note: String?

    private let environment: AppEnvironment
    /// Only the last reading counts, and none that began before a change.
    private var generation = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    private func scanner() throws -> LaunchItemScanner {
        LaunchItemScanner(
            config: try environment.scanConfig(), home: environment.home, systemLibrary: environment.systemLibrary,
            control: environment.agents, isBlocked: environment.isAgentBlocked)
    }

    func items(_ place: LaunchItem.Place) -> [LaunchItem] { found?.items.filter { $0.place == place } ?? [] }

    func read() async {
        guard changing == nil else { return }
        generation += 1
        let turn = generation
        do {
            let scanner = try scanner()
            let scan = try await Task.detached { try scanner.scan() }.value
            if turn == generation, scan != found { found = scan }
        } catch {
            guard turn == generation else { return }
            errorMessage = message(for: error)
        }
    }

    func canSwitch(_ item: LaunchItem) -> Bool {
        item.lock == nil && !item.isBlocked && item.isOn != nil && changing == nil
    }

    /// Turning on acts right away. Turning off asks first.
    func toggle(_ item: LaunchItem, on: Bool) async {
        guard canSwitch(item), item.isOn != on else { return }
        if on { await set(item, on: true) } else { asking = item }
    }

    /// The answer. It takes the item from the question: by the time it runs, the alert has
    /// already closed and cleared `asking`.
    func turnOff(_ item: LaunchItem) async {
        asking = nil
        guard canSwitch(item) else { return }
        await set(item, on: false)
    }

    private func set(_ item: LaunchItem, on: Bool) async {
        guard changing == nil else { return }
        changing = item.id
        generation += 1
        errorMessage = nil
        note = nil
        do {
            let change = LaunchItemSwitch(scanner: try scanner(), control: environment.agents, history: environment.history)
            switch await Task.detached(operation: { change.set(item, on: on) }).value {
            case .done: break
            case .later(let detail): note = detail
            case .refused(let detail), .failed(let detail): errorMessage = detail
            }
        } catch {
            errorMessage = message(for: error)
        }
        changing = nil
        await read()
    }

    func openSettings() { environment.loginItem.openSettings() }

    func reset() {
        guard changing == nil else { return }
        found = nil
        asking = nil
        note = nil
    }
}
