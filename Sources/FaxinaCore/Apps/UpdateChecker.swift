import Foundation

public struct UpdateItem: Sendable, Equatable, Identifiable {
    public enum Source: Sendable, Equatable {
        case appStore
        /// Asked at this address, that is inside the app.
        case feed(host: String)
        /// With the name Homebrew gives it.
        case homebrew(String, isCask: Bool)
        case none
    }

    public enum Status: Sendable, Equatable {
        case outdated(String)
        /// There is a new one, that this macOS does not run.
        case needsSystem(String)
        case current
        /// Homebrew does not point to a new one. It does not say of every app why.
        case notListed
        /// And why.
        case unknown(String)
    }

    public var name: String
    /// `nil` for what is not an app.
    public var path: String?
    public var installed: String
    public var source: Source
    public var status: Status

    /// A program and an app of Homebrew may have the same name.
    public var id: String {
        if let path { return path }
        if case .homebrew(_, isCask: true) = source { return "cask/" + name }
        return "formula/" + name
    }
}

/// Finds out which apps have a new version, asking only where each one already updates
/// itself. It downloads and installs nothing.
public struct UpdateChecker: Sendable {
    private let catalog: AppCatalog
    private let ownID: String?
    private let fetcher: UpdateFetcher
    private let runner: ToolRunner
    private let country: String
    private let system: String

    public init(
        config: Config, home: URL, applications: [URL], caskrooms: [URL]? = nil, toolFolders: [String]? = nil,
        fetcher: UpdateFetcher, country: String? = Locale.current.region?.identifier, system: OperatingSystemVersion? = nil,
        ownID: String? = Bundle.main.bundleIdentifier
    ) {
        let home = URL(fileURLWithPath: SafetyFS.join(SafetyFS.canonical(SafetyFS.split(home.path))))
        catalog = AppCatalog(
            applications: applications, systemLibrary: URL(fileURLWithPath: "/var/empty"),
            caskrooms: caskrooms ?? AppCatalog.standardCaskrooms,
            exclusions: FileExclusions(protectedPaths: config.protectedPaths, home: home))
        self.ownID = ownID
        self.fetcher = fetcher
        runner = ToolRunner(home: home, folders: toolFolders ?? ToolRunner.standardFolders(home: home))
        // The region of the Mac may be a group of countries, that has no store.
        self.country = country.flatMap { $0.utf8.count == 2 && $0.utf8.allSatisfy { (0x41...0x5A).contains($0 & 0xDF) } ? $0.lowercased() : nil } ?? "us"
        let now = system ?? ProcessInfo.processInfo.operatingSystemVersion
        self.system = "\(now.majorVersion).\(now.minorVersion).\(now.patchVersion)"
    }

    /// Who would be asked, without asking.
    public struct Preview: Sendable, Equatable {
        public var appStore: Int { storeIDs.count }
        /// By name, in order.
        public var hosts: [String] = []
        public var usesHomebrew = false
        /// Apps with no way to know.
        public var silent = 0
        /// A protected folder of apps was not looked at.
        public var isProtected = false
        var storeIDs = Set<String>()
        var apps: [App] = []

        /// Nobody is asked about anything that `shown` did not tell.
        public func fits(in shown: Preview) -> Bool {
            storeIDs.isSubset(of: shown.storeIDs) && Set(hosts).isSubset(of: shown.hosts) && (!usesHomebrew || shown.usesHomebrew)
        }
    }

    public func preview() -> Preview {
        var preview = Preview()
        var hosts = Set<String>()
        preview.apps = apps()
        preview.isProtected = catalog.isProtected
        for app in preview.apps {
            switch app.source {
            case .appStore: preview.storeIDs.insert(app.info.bundleID)
            case .feed(let host): hosts.insert(host)
            case .homebrew: break
            case .none: preview.silent += 1
            }
        }
        preview.hosts = hosts.sorted()
        preview.usesHomebrew = (try? runner.program("brew")) != nil
        return preview
    }

    struct App: Sendable, Equatable {
        var info: AppCatalog.UpdateInfo
        var source: UpdateItem.Source
    }

    private func apps() -> [App] {
        catalog.updateInfo().compactMap { info in
            guard info.bundleID.lowercased() != ownID?.lowercased() else { return nil }
            if info.isFromAppStore { return App(info: info, source: .appStore) }
            // The ones of the system update with it.
            guard !CacheEntry.isApple(info.bundleID) else { return nil }
            if let feed = info.feed, UpdateFetcher.isSafe(feed), let host = feed.host() {
                return App(info: info, source: .feed(host: host.lowercased()))
            }
            if let cask = info.cask { return App(info: info, source: .homebrew(cask, isCask: true)) }
            return App(info: info, source: .none)
        }
    }

    /// Asks only what the preview says. One failure is about one app, or about one source,
    /// and never ends the search.
    public func check(_ preview: Preview, progress: (@Sendable (String) -> Void)? = nil) async throws -> [UpdateItem] {
        let apps = preview.apps
        progress?("App Store")
        let store = try await askStore(apps.filter { $0.source == .appStore }.map(\.info.bundleID))
        progress?("Homebrew")
        let brew = preview.usesHomebrew ? try await askBrew() : .success(nil)
        var items: [UpdateItem] = []
        var named = Set<String>()

        for app in apps {
            try Task.checkCancellation()
            let info = app.info
            var status = UpdateItem.Status.unknown("o app não diz onde ver se há versão nova")
            switch app.source {
            case .appStore: status = self.status(info, store)
            case .feed: break
            case .homebrew(let cask, _):
                named.insert(cask)
                status = self.status(info, cask, brew)
            case .none:
                if info.feed != nil { status = .unknown("o endereço que está dentro do app não é seguro") }
            }
            items.append(
                UpdateItem(name: info.name, path: info.path, installed: info.version, source: app.source, status: status))
        }

        // A few at a time: each one is a different server.
        let feeds = apps.indices.filter { if case .feed = apps[$0].source { true } else { false } }
        try await withThrowingTaskGroup(of: (Int, UpdateItem.Status).self) { group in
            var waiting = feeds.makeIterator()
            func next() {
                guard let index = waiting.next(), let feed = apps[index].info.feed else { return }
                let info = apps[index].info
                group.addTask { (index, try await self.askFeed(feed, info, progress)) }
            }
            for _ in 0..<6 { next() }
            while let (index, status) = try await group.next() {
                items[index].status = status
                next()
            }
        }

        if case .success(let found?) = brew {
            // What has no app, or has one that updates itself in another way.
            for item in found where !(item.isCask && named.contains(item.name)) && !item.isPinned {
                guard !item.isCask || !apps.contains(where: { $0.info.cask == item.name }) else { continue }
                items.append(
                    UpdateItem(
                        name: item.name, path: nil, installed: item.installed,
                        source: .homebrew(item.name, isCask: item.isCask), status: item.latest.map { .outdated($0) } ?? Self.strange))
            }
        } else if case .failure(let failure) = brew, !items.contains(where: { if case .homebrew = $0.source { true } else { false } }) {
            items.append(
                UpdateItem(name: "Homebrew", path: nil, installed: "", source: .none, status: .unknown(failure.errorDescription ?? "")))
        }
        return items
    }

    // MARK: - App Store

    private typealias Store = Result<[String: UpdateAnswers.StoreApp], UpdateFetcher.Failure>

    private func askStore(_ ids: [String]) async throws -> Store {
        var found: [String: UpdateAnswers.StoreApp] = [:]
        let ids = ids.filter(AppCatalog.isIdentifier)
        for start in stride(from: 0, to: ids.count, by: 50) {
            do {
                let data = try await fetcher.fetch(.appStore(ids: Array(ids[start..<min(start + 50, ids.count)]), country: country))
                found.merge(try UpdateAnswers.store(data)) { $1 }
            } catch let failure as UpdateFetcher.Failure {
                return .failure(failure)
            }
        }
        return .success(found)
    }

    private func status(_ info: AppCatalog.UpdateInfo, _ store: Store) -> UpdateItem.Status {
        switch store {
        case .failure(let failure): return .unknown(failure.errorDescription ?? "")
        case .success(let apps):
            guard let app = apps[info.bundleID.lowercased()] else { return .unknown("a App Store do seu país não tem este app") }
            guard app.isForMac else { return .unknown("a App Store só informa a versão para iPhone e iPad") }
            guard UpdateAnswers.isVersion(info.version) else { return Self.noVersion }
            guard UpdateAnswers.isNewer(app.version, than: info.version) else { return .current }
            return runs(from: app.minimumSystem) ? .outdated(app.version) : .needsSystem(app.version)
        }
    }

    private static let noVersion = UpdateItem.Status.unknown("o app não diz a própria versão")
    private static let strange = UpdateItem.Status.unknown("o Homebrew informou uma versão que a Faxina não entende")

    private func runs(from minimum: String?) -> Bool { minimum.map { !UpdateAnswers.isNewer($0, than: system) } ?? true }

    // MARK: - Feed

    private func askFeed(
        _ feed: URL, _ info: AppCatalog.UpdateInfo, _ progress: (@Sendable (String) -> Void)?
    ) async throws -> UpdateItem.Status {
        progress?(info.name)
        do {
            guard UpdateAnswers.isVersion(info.build) else { return Self.noVersion }
            let answer = try UpdateAnswers.feed(try await fetcher.fetch(.feed(feed)))
            let items = answer.items
            let new = items.filter { UpdateAnswers.isNewer($0.build, than: info.build) }
            func newest(_ items: [UpdateAnswers.FeedItem]) -> UpdateAnswers.FeedItem? {
                items.max { UpdateAnswers.isNewer($1.build, than: $0.build) }
            }
            let fits = new.filter { runs(from: $0.minimumSystem) && !($0.maximumSystem.map { UpdateAnswers.isNewer(system, than: $0) } ?? false) }
            if let best = newest(fits) { return .outdated(best.version ?? best.build) }
            if let next = newest(new) { return .needsSystem(next.version ?? next.build) }
            if answer.hasUnknown { return .unknown("a lista do app tem versões que a Faxina não entende") }
            guard let last = newest(items) else { return .unknown("a lista de versões do app está vazia") }
            // A list that stopped in the past says nothing about today.
            return UpdateAnswers.isNewer(info.build, than: last.build)
                ? .unknown("a lista do app só tem versões mais antigas que a sua") : .current
        } catch let failure as UpdateFetcher.Failure {
            return .unknown(failure.errorDescription ?? "")
        }
    }

    // MARK: - Homebrew

    private func status(
        _ info: AppCatalog.UpdateInfo, _ cask: String, _ brew: Result<[UpdateAnswers.BrewItem]?, UpdateFetcher.Failure>
    ) -> UpdateItem.Status {
        let found: [UpdateAnswers.BrewItem]
        switch brew {
        case .failure(let failure): return .unknown(failure.errorDescription ?? "")
        case .success(nil): return .unknown("o Homebrew não foi encontrado")
        case .success(let items?): found = items
        }
        guard let item = found.first(where: { $0.isCask && $0.name == cask }) else { return .notListed }
        guard !item.isPinned else { return .unknown("está preso a uma versão no Homebrew") }
        guard let latest = item.latest else { return Self.strange }
        // The app may have updated by itself, and Homebrew goes by what it installed.
        guard UpdateAnswers.isVersion(info.version), !UpdateAnswers.isNewer(latest, than: info.version) else { return .outdated(latest) }
        return UpdateAnswers.isNewer(info.version, than: latest) ? .notListed : .current
    }

    /// `nil` when there is no Homebrew.
    private func askBrew() async throws -> Result<[UpdateAnswers.BrewItem]?, UpdateFetcher.Failure> {
        let runner = runner
        let asking = Task.detached { () -> Result<[UpdateAnswers.BrewItem]?, UpdateFetcher.Failure> in
            do {
                guard let program = try runner.program("brew") else { return .success(nil) }
                let answer = try runner.run(
                    program, ["outdated", "--json=v2"], in: runner.home.path, limit: .simulation, network: true, extra: Self.brewEnvironment,
                    isCancelled: { Task.isCancelled })
                guard answer.status == 0 else { return .failure(UpdateFetcher.Failure("o Homebrew não conseguiu verificar")) }
                // Without the network it goes on with the list it had, and says so only here.
                guard !String(decoding: answer.stderr, as: UTF8.self).lowercased().contains("falling back to cached") else {
                    return .failure(UpdateFetcher.Failure("o Homebrew não conseguiu baixar a lista de versões"))
                }
                return .success(try UpdateAnswers.brew(answer.stdout))
            } catch let failure as UpdateFetcher.Failure {
                return .failure(failure)
            } catch {
                return .failure(UpdateFetcher.Failure((error as? LocalizedError)?.errorDescription ?? "o Homebrew não respondeu"))
            }
        }
        let answer = await withTaskCancellationHandler { await asking.value } onCancel: { asking.cancel() }
        try Task.checkCancellation()
        return answer
    }

    /// It brings the list of versions up to date, but not Homebrew itself.
    static let brewEnvironment = [
        "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_FORCE_API_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1",
        "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "HOMEBREW_NO_EMOJI": "1",
    ]

    /// To copy. `nil` when nothing of Homebrew has a new version.
    public static func command(_ items: [UpdateItem]) -> String? {
        func names(_ wanted: Bool) -> String? {
            let names = items.compactMap { item -> String? in
                guard case .outdated = item.status, case .homebrew(let name, wanted) = item.source else { return nil }
                return name
            }
            return names.isEmpty ? nil : "brew upgrade --\(wanted ? "cask" : "formula") " + names.joined(separator: " ")
        }
        let commands = [names(false), names(true)].compactMap { $0 }
        return commands.isEmpty ? nil : commands.joined(separator: " && ")
    }
}
