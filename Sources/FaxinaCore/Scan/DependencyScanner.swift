import CryptoKit
import Foundation

public struct DependencyScanner: Sendable {
    public let config: Config

    private let relations: ProjectRelations

    /// `config.roots` and `config.protectedPaths` must already be absolute.
    public init(config: Config) {
        self.config = config
        relations = ProjectRelations()
    }

    init(config: Config, home: String) {
        self.config = config
        relations = ProjectRelations(home: home)
    }

    /// Read only. Never modifies anything on disk.
    /// Throws `CancellationError` when the task is cancelled, never part of a plan.
    public func scan(
        now: Date = Date(),
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Plan {
        let reporter = ProgressReporter(progress)
        // The work blocks on the file system and on git: keep it off the cooperative pool.
        let plan = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: run(now: now, progress: reporter))
                }
            }
        } onCancel: {
            reporter.cancel()
        }
        // What was cut short has unread folders in it.
        if reporter.isCancelled { throw CancellationError() }
        return plan
    }
}

extension DependencyScanner {
    /// A match with its install unit worked out.
    private struct Located: Sendable {
        var match: RuleMatch
        var projectPath: String
        var lockfile: String?
        /// The lockfile is further up and no workspace says it covers this folder.
        var lockfileUnconfirmed = false
        /// Folder checked for recent work; may be larger than the project.
        var activityPath = ""

        var needsLockfile: Bool { !(match.rule.require.lockfiles ?? []).isEmpty }
    }

    /// Passed every check, only the size is missing.
    private struct Approved: Sendable {
        var located: Located
        var lastActivity: Date
        var identity: FileIdentity
        var action: ActionKind
        var risk: Risk
        var notes: [String]
    }

    private enum Verdict: Sendable {
        case approved(Approved)
        case skipped(Skipped)
    }

    private func run(now: Date, progress: ProgressReporter) -> Plan {
        let protected = ProtectedPaths(config.protectedPaths)
        var skipped: [Skipped] = []
        let roots = scanRoots(protected: protected, skipped: &skipped)

        let walked = DependencyWalker(rules: config.rules, protected: protected)
            .walk(roots: roots, progress: progress)
        skipped += walked.skipped

        var located: [Located] = []
        for match in walked.matches {
            // Removing the folder would take the protected path with it.
            if protected.isContained(in: match.path) {
                skipped.append(Skipped(path: match.path, reason: "Contém um caminho protegido pela configuração."))
                continue
            }
            var item = locate(match)
            item.activityPath = relations.activityUnit(of: item.projectPath, root: match.root)
            located.append(item)
        }

        let cutoff = now.addingTimeInterval(-TimeInterval(config.idleDays) * 86_400)
        let activity = projectActivity(Set(located.map(\.activityPath)), cutoff: cutoff, progress: progress)

        var idle: [(Located, ProjectActivity, Date)] = []
        for item in located {
            let project = activity[item.activityPath]
            guard let project, let newest = project.newest else {
                skipped.append(
                    Skipped(
                        path: item.match.path,
                        reason: "Não foi possível determinar a última atividade do projeto.",
                        unread: (project?.errors ?? 1) > 0))
                continue
            }
            guard newest < cutoff else {
                skipped.append(
                    Skipped(
                        path: item.match.path,
                        reason: "Projeto ativo: houve alterações nos últimos \(config.idleDays) dias."))
                continue
            }
            idle.append((item, project, newest))
        }

        var approved: [Approved] = []
        let pathGuard = PathGuard(
            allowedRoots: roots.map { url($0) },
            protectedPaths: config.protectedPaths.map { url($0) })
        progress.resetSteps()
        let total = idle.count
        let verdicts = parallelMap(idle) { item, project, newest in
            if progress.isCancelled { return Verdict.skipped(Skipped(path: item.match.path, reason: "")) }
            let verdict = verify(item, activity: project, lastActivity: newest, pathGuard: pathGuard)
            progress.step(total: total) { "Verificando \($0)/\($1): \(item.match.path)" }
            return verdict
        }
        for verdict in verdicts {
            switch verdict {
            case .approved(let value): approved.append(value)
            case .skipped(let value): skipped.append(value)
            }
        }

        let candidates = measure(approved, now: now, skipped: &skipped, progress: progress)

        return Plan(
            id: Self.planID(at: now),
            createdAt: now,
            roots: roots,
            candidates: candidates.sorted {
                $0.realSize != $1.realSize ? $0.realSize > $1.realSize : $0.path < $1.path
            },
            skipped: skipped.sorted { ($0.path, $0.reason) < ($1.path, $1.reason) })
    }

    /// Canonical roots, without the ones nested inside another (they would be walked twice).
    private func scanRoots(protected: ProtectedPaths, skipped: inout [Skipped]) -> [String] {
        var resolved: [String] = []
        for root in config.roots {
            guard let path = FileSystem.realPath(root), FileSystem.isDirectory(path) else {
                skipped.append(Skipped(path: root, reason: "Pasta raiz não encontrada ou inacessível.", unread: true))
                continue
            }
            if protected.covers(path) {
                skipped.append(
                    Skipped(
                        path: path, reason: "Caminho protegido pela configuração: não foi analisado.", unread: true))
                continue
            }
            resolved.append(path)
        }

        var roots: [String] = []
        for path in resolved.sorted(by: { $0.count < $1.count }) {
            let isCovered = roots.contains { path == $0 || path.hasPrefix(FileSystem.join($0, "")) }
            if !isCovered { roots.append(path) }
        }
        return roots.sorted()
    }

    /// Looks for a lockfile next to the folder and then upwards, stopping at the
    /// enclosing Git repository or at the scan root, whichever comes first. A
    /// lockfile further up only counts inside that repository or when its folder
    /// declares a workspace listing this one: a stray file in a folder that just
    /// groups projects says nothing about them.
    private func locate(_ match: RuleMatch) -> Located {
        var located = Located(match: match, projectPath: match.parent, lockfile: nil)
        guard let names = match.rule.require.lockfiles, !names.isEmpty else { return located }

        let inRepository = relations.repository(of: match.parent) != nil
        var directory = match.parent
        while true {
            let related = { (name: String) in
                directory == match.parent || inRepository
                    || Workspace.declares(directory, member: match.parent, lockfile: name)
            }
            if let name = names.first(where: {
                FileSystem.isFile(FileSystem.join(directory, $0)) && related($0)
            }) {
                located.projectPath = directory
                located.lockfile = name
                located.lockfileUnconfirmed =
                    directory != match.parent
                    && !Workspace.declares(directory, member: match.parent, lockfile: name)
                break
            }
            // `.git` is a folder in a clone and a file in worktrees and submodules.
            if directory == match.root || FileSystem.exists(FileSystem.join(directory, ".git")) { break }
            let parent = FileSystem.parent(of: directory)
            if parent == directory { break }
            directory = parent
        }
        return located
    }

    private func projectActivity(
        _ projects: Set<String>, cutoff: Date, progress: ProgressReporter
    ) -> [String: ProjectActivity] {
        let rules = RuleIndex(config.rules)
        let repositories = relations
        let paths = projects.sorted()
        // In a repository, work in any checkout keeps the folders of all of them.
        let checkouts = paths.map { path in
            repositories.repository(of: path) == path
                ? repositories.checkouts(of: path) : Checkouts(folders: [path])
        }
        // Each folder is walked once, however many projects share it.
        let folders = Set(checkouts.flatMap(\.folders)).sorted()
        progress.resetSteps()
        let measured = parallelMap(folders) { folder in
            if progress.isCancelled { return ProjectActivity(newest: nil, errors: 0) }
            let activity = ProjectActivity.measure(directory: folder, rules: rules, activeSince: cutoff, isCancelled: { progress.isCancelled })
            progress.step(total: folders.count) { "Atividade \($0)/\($1): \(folder)" }
            return activity
        }
        let walked = Dictionary(uniqueKeysWithValues: zip(folders, measured))

        let results = zip(paths, checkouts).map { path, checkouts in
            var activity = ProjectActivity.combine(
                checkouts.folders.compactMap { walked[$0] }, errors: checkouts.errors)
            if let newest = activity.newest, repositories.repository(of: path) == path {
                let operations = checkouts.folders.compactMap(ProjectRelations.lastGitOperation)
                activity.newest = max(newest, operations.max() ?? newest)
            }
            return activity
        }
        return Dictionary(uniqueKeysWithValues: zip(paths, results))
    }

    /// Safety checks for one idle match.
    private func verify(
        _ item: Located, activity: ProjectActivity, lastActivity: Date, pathGuard: PathGuard
    ) -> Verdict {
        let path = item.match.path
        let rule = item.match.rule
        func skip(_ reason: String, unread: Bool = false) -> Verdict {
            .skipped(Skipped(path: path, reason: reason, unread: unread))
        }

        var action = rule.action
        var risk = Risk.low
        var notes: [String] = []

        if item.needsLockfile {
            if let lockfile = item.lockfile, item.lockfileUnconfirmed {
                risk = .medium
                notes.append(
                    "Lockfile encontrado acima, no mesmo repositório (\(FileSystem.join(item.projectPath, lockfile))), mas nenhum workspace declarado lista este projeto: confira se ele cobre estas dependências."
                )
            } else if let lockfile = item.lockfile {
                notes.append("Lockfile encontrado (\(lockfile)): dá para recriar as mesmas versões.")
            } else {
                action = .trash
                risk = .medium
                notes.append(
                    "Nenhum lockfile encontrado: as versões podem mudar ao reinstalar, então vai para a Lixeira em vez de ser apagada."
                )
            }
        }

        do {
            try pathGuard.check(url(path))
        } catch let error as GuardError {
            return skip(Self.describe(error))
        } catch {
            return skip("A verificação de segurança falhou: \(SystemMessage.describe(error))")
        }

        // Always asked: tracked files and repositories inside exclude the folder
        // whatever the rule says. `gitIgnored` only decides about "not ignored".
        switch GitGuard().status(of: url(path)) {
        case .ignored:
            break
        case .notARepository:
            risk = .medium
            notes.append("Fora de um repositório Git: não dá para confirmar que a pasta é ignorada.")
        case .notIgnored:
            if rule.require.gitIgnored { return skip("A pasta não está ignorada pelo Git.") }
            risk = .medium
            notes.append("A pasta não está ignorada pelo Git, mas a regra permite.")
        case .hasTrackedFiles:
            return skip("A pasta contém arquivos versionados no Git.")
        case .isRepository:
            return skip("A pasta é um repositório Git, que pode ter trabalho que só existe ali: foi mantida.")
        case .containsRepository(let repository):
            return skip(
                "A pasta tem um repositório Git dentro (\(repository)), que pode ter trabalho que só existe ali: foi mantida."
            )
        case .unknown(let message):
            return skip("O Git não confirmou que é seguro remover, a pasta foi mantida. Detalhe: \(message)", unread: true)
        }

        if activity.errors > 0 {
            return skip(
                "Parte do projeto (ou de uma worktree dele) não pôde ser lida, então pode haver trabalho recente: foi mantida.",
                unread: true
            )
        }

        switch ContentGuard.verdict(folder: path, rule: rule, parent: item.match.parent) {
        case .regenerable:
            break
        case .trashOnly(let note):
            risk = .medium
            notes.append(note)
        case .keep(let reason):
            return skip(reason)
        case .unreadable(let reason):
            return skip(reason, unread: true)
        }


        do {
            // Taken before measuring, so changes made from here on are detected.
            let identity = try PathGuard.identity(of: url(path))
            return .approved(
                Approved(
                    located: item, lastActivity: lastActivity, identity: identity,
                    action: action, risk: risk, notes: notes))
        } catch {
            return skip("Não foi possível ler a identificação da pasta.", unread: true)
        }
    }

    /// One meter for the whole scan, so shared blocks are counted once. The meter
    /// is thread safe: the total does not depend on the order, but which of two
    /// folders measured at the same time gets credit for shared blocks may vary.
    private func measure(
        _ approved: [Approved], now: Date, skipped: inout [Skipped], progress: ProgressReporter
    ) -> [Candidate] {
        let meter = RealSizeMeter()
        let ordered = approved.sorted { $0.located.match.path < $1.located.match.path }
        progress.resetSteps()
        let sizes = parallelMap(ordered) { item -> SizeMeasurement? in
            if progress.isCancelled { return nil }
            let size = try? meter.measure(url(item.located.match.path)) { progress.isCancelled }
            progress.step(total: ordered.count) { "Medindo \($0)/\($1): \(item.located.match.path)" }
            return size
        }

        var candidates: [Candidate] = []
        for (item, size) in zip(ordered, sizes) {
            let match = item.located.match
            guard let size else {
                skipped.append(
                    Skipped(path: match.path, reason: "Não foi possível medir o tamanho da pasta.", unread: true))
                continue
            }
            // Removing the folder would reach into the other volume.
            if size.otherVolumes > 0 {
                skipped.append(
                    Skipped(path: match.path, reason: "Há outro volume montado dentro da pasta: foi mantida."))
                continue
            }

            let days = Int(now.timeIntervalSince(item.lastActivity) / 86_400)
            var notes = ["Projeto sem alterações há \(days) dias."] + item.notes
            if size.errors > 0 {
                notes.append("\(size.errors) item(ns) não puderam ser lidos: o tamanho pode estar subestimado.")
            }

            candidates.append(
                Candidate(
                    id: Self.candidateID(ruleID: match.rule.id, path: match.path),
                    ruleID: match.rule.id,
                    path: match.path,
                    projectPath: item.located.projectPath,
                    action: item.action,
                    apparentSize: size.apparent,
                    realSize: size.real,
                    lastActivity: item.lastActivity,
                    howToRecreate: match.rule.regenerate,
                    reason: notes.joined(separator: " "),
                    risk: item.risk,
                    identity: item.identity))
        }
        return candidates
    }

    private func url(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }

    private static func describe(_ error: GuardError) -> String {
        switch error {
        case .notFound: "A pasta não existe mais."
        case .outsideAllowedRoots: "A pasta está fora das pastas configuradas."
        case .protectedPath: "Caminho protegido pela configuração."
        case .symbolicLink: "O caminho é um link simbólico."
        case .otherVolume: "A pasta está em outro volume."
        }
    }

    public static func candidateID(ruleID: String, path: String) -> String {
        let digest = SHA256.hash(data: Data("\(ruleID)\0\(path)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `yyyyMMdd-HHmmss-xxxx`, local time.
    public static func planID(at date: Date) -> String {
        let suffix = String(format: "%04x", UInt16.random(in: .min ... .max))
        return "\(planClock().string(from: date))-\(suffix)"
    }

    /// How the names of the plans tell the time.
    static func planClock() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }
}
