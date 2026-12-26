import FaxinaCore
import Foundation

/// Said to the assistant, so never with a whole path in it.
struct ToolboxError: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}

/// What an assistant can ask for. It reads, and saves plans in Faxina's own folder: there is
/// no tool that removes, and none that widens what the person chose in the settings.
public struct Toolbox: Sendable {
    enum Tool: String, CaseIterable {
        case space = "espaco_em_disco"
        case search = "procurar_projetos_parados"
        case show = "ver_plano"
        case build = "montar_plano"
    }

    static let pageSize = 100
    /// Plans one connection may save.
    static let mostPlans = 50

    private let config: @Sendable () throws -> Config
    private let plans: PlanStore
    private let assistants: AssistantStore
    private let suggestions: SuggestionStore
    private let space: @Sendable () -> DiskSpace?
    private let home: URL
    private let limits = Limits()

    /// What the person has: configuration, plans and disk.
    public static var live: Toolbox {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Toolbox(
            config: { try ConfigStore.loadForApply() }, plans: PlanStore(), assistants: AssistantStore(),
            suggestions: SuggestionStore(), space: { DiskSpace.read(at: home) }, home: home)
    }

    init(
        config: @escaping @Sendable () throws -> Config, plans: PlanStore, assistants: AssistantStore,
        suggestions: SuggestionStore, space: @escaping @Sendable () -> DiskSpace?, home: URL
    ) {
        self.config = config
        self.plans = plans
        self.assistants = assistants
        self.suggestions = suggestions
        self.space = space
        self.home = home
    }

    private final class Limits: @unchecked Sendable {
        private let lock = NSLock()
        private var isSearching = false
        private var saved = 0

        func startSearch() -> Bool {
            lock.withLock {
                if isSearching { return false }
                isSearching = true
                return true
            }
        }
        func endSearch() { lock.withLock { isSearching = false } }

        func countPlan() -> Bool {
            lock.withLock {
                guard saved < Toolbox.mostPlans else { return false }
                saved += 1
                return true
            }
        }
    }

    // MARK: - Definitions

    static let definitions: [JSON] = [
        define(
            .space, "Espaço em disco", "Mostra o tamanho e o espaço livre do disco do Mac.", readOnly: true, [:]),
        define(
            .search, "Procurar projetos parados",
            "Procura pastas recriáveis (como node_modules e target) de projetos parados, só nas pastas que a pessoa "
                + "escolheu na Faxina, e salva o resultado num plano. Não remove nada. Pode levar minutos.",
            readOnly: false,
            [
                "pasta": [
                    "type": "string",
                    "description": "Opcional. Mostra só o que está nesta pasta, que precisa ser uma das escolhidas ou estar dentro de uma. Começa com ~/ ou /.",
                ],
                "dias_parado": [
                    "type": "integer", "minimum": 0,
                    "description": "Opcional. Mínimo de dias sem atividade. Só vale se for maior que o dos ajustes.",
                ],
            ]),
        define(
            .show, "Ver plano", "Lista os itens de um plano salvo, do maior para o menor, em páginas de \(pageSize).",
            readOnly: true,
            [
                "plano": ["type": "string", "description": "Identificador do plano."],
                "a_partir_de": [
                    "type": "integer", "minimum": 0,
                    "description": "Opcional. Quantos itens pular: use o valor de proxima_pagina.",
                ],
            ], required: ["plano"]),
        define(
            .build, "Montar plano",
            "Salva um plano novo só com os itens escolhidos de outro plano, para a pessoa conferir e aplicar. "
                + "Não remove nada.",
            readOnly: false,
            [
                "plano": ["type": "string", "description": "Identificador do plano de onde vêm os itens."],
                "itens": [
                    "type": "array", "items": ["type": "string"], "minItems": 1,
                    "description": "Os id dos itens que ficam no plano novo.",
                ],
            ], required: ["plano", "itens"]),
    ]

    private static func define(
        _ tool: Tool, _ title: String, _ description: String, readOnly: Bool, _ properties: [String: JSON],
        required: [String] = []
    ) -> JSON {
        [
            "name": .string(tool.rawValue), "title": .string(title), "description": .string(description),
            "inputSchema": [
                "type": "object", "properties": .object(properties),
                "required": .array(required.map(JSON.string)), "additionalProperties": false,
            ],
            "annotations": [
                "title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": false,
                "idempotentHint": .bool(readOnly), "openWorldHint": false,
            ],
        ]
    }

    // MARK: - Running

    func run(_ tool: Tool, _ arguments: JSON, progress: @escaping @Sendable () -> Void) async throws -> JSON {
        try checkIsOpen()
        let answer: JSON
        switch tool {
        case .space:
            _ = try Arguments(arguments, allowed: [])
            guard let space = space() else { throw ToolboxError("O macOS não informou o espaço em disco.") }
            answer = [
                "total_bytes": .int(Int(space.total)), "livre_bytes": .int(Int(space.free)),
                "total": .string(DisplayText.size(space.total)), "livre": .string(DisplayText.size(space.free)),
            ]
        case .search: answer = try await search(Arguments(arguments, allowed: ["pasta", "dias_parado"]), progress)
        case .show: answer = try show(Arguments(arguments, allowed: ["plano", "a_partir_de"]))
        case .build: answer = try build(Arguments(arguments, allowed: ["plano", "itens"]))
        }
        // It may have been turned off meanwhile, and a search takes minutes.
        try checkIsOpen()
        return answer
    }

    /// Asked every time: turning it off counts for a connection already open.
    private func checkIsOpen() throws {
        try Task.checkCancellation()
        guard (try? assistants.isEnabled()) == true else {
            throw ToolboxError(
                "A Faxina está fechada para assistentes. Quem abre é a pessoa, nos Ajustes da Faxina, em Assistentes, ou no "
                    + "Terminal: faxina mcp --enable")
        }
    }

    private func search(_ arguments: Arguments, _ progress: @escaping @Sendable () -> Void) async throws -> JSON {
        var config = try readSettings()
        if let days = try arguments.integer("dias_parado") {
            guard days >= config.idleDays else {
                throw ToolboxError("O mínimo nos ajustes é de \(config.idleDays) dias parado, e daqui só dá para pedir mais.")
            }
            config.idleDays = days
        }
        let scope = try arguments.text("pasta").map { try narrow(to: $0, config) }

        guard limits.startSearch() else { throw ToolboxError("Já há uma procura em andamento. Espere ela terminar.") }
        defer { limits.endSearch() }
        // Always from the folders the person chose: whether a project is idle may depend on
        // what is around the folder asked for.
        var found = try await DependencyScanner(config: config).scan(progress: { _ in progress() })
        if let scope {
            found.candidates.removeAll { !scope.contains($0.path) }
            found.skipped.removeAll { !scope.contains($0.path) }
        }
        // What was protected meanwhile is not told.
        let settings = try readSettings()
        return try describe(save(found), settings, from: 0)
    }

    private func show(_ arguments: Arguments) throws -> JSON {
        let settings = try readSettings()
        let from = try arguments.integer("a_partir_de") ?? 0
        guard from >= 0 else { throw ToolboxError("\"a_partir_de\" não pode ser negativo.") }
        return try describe(plan(arguments), settings, from: from)
    }

    private func build(_ arguments: Arguments) throws -> JSON {
        let settings = try readSettings()
        let source = try plan(arguments)
        let wanted = Set(try arguments.texts("itens"))
        guard !wanted.isEmpty else { throw ToolboxError("Escolha pelo menos um item.") }
        let answer = Answer(home: home, rules: settings.rules)
        let chosen = try tellable(source, settings).filter { wanted.contains(answer.id($0)) }
        // All or nothing: a plan missing something would not be what was asked for.
        guard Set(chosen.map(answer.id)) == wanted else {
            throw ToolboxError("Há itens que não estão nesse plano ou que não valem mais. Nada foi salvo: veja o plano de novo.")
        }
        // The date stays that of the scan: what changed in a folder since then keeps it from
        // being removed.
        let plan = Plan(
            id: DependencyScanner.planID(at: Date()), createdAt: source.createdAt, roots: source.roots,
            candidates: chosen, skipped: [], origin: Plan.assistantOrigin)
        let saved = try save(plan)
        // Without this the plan is still good in the Terminal: not a reason to fail.
        try? suggestions.offer(saved.id)
        return try describe(saved, settings, from: 0)
    }

    // MARK: - Pieces

    private func readSettings() throws -> Config {
        let config: Config
        do {
            config = try self.config()
        } catch {
            throw ToolboxError("A configuração da Faxina tem um problema. A pessoa pode ver qual é com: faxina config")
        }
        guard !config.roots.isEmpty else {
            throw ToolboxError("A pessoa ainda não escolheu pastas para analisar. Isso é feito nos Ajustes da Faxina.")
        }
        do {
            try ConfigStore.validate(config, home: home)
        } catch {
            throw ToolboxError("A configuração da Faxina tem um problema. A pessoa pode ver qual é com: faxina config")
        }
        return config
    }

    /// The refusal is always the same, and the disk is not asked: it does not tell what
    /// exists elsewhere, nor what is protected.
    private func narrow(to folder: String, _ config: Config) throws -> RootScope {
        let path = folder == "~" || folder.hasPrefix("~/") ? home.path + folder.dropFirst() : folder
        guard let scope = RootScope(path, roots: config.roots) else {
            throw ToolboxError("Essa pasta não está entre as que a pessoa escolheu na Faxina.")
        }
        return scope
    }

    private func check(_ config: Config) -> PathGuard {
        PathGuard(
            allowedRoots: config.roots.map { URL(fileURLWithPath: $0) },
            protectedPaths: config.protectedPaths.map { URL(fileURLWithPath: $0) })
    }

    private func plan(_ arguments: Arguments) throws -> Plan {
        guard let id = try arguments.text("plano") else { throw ToolboxError("Falta \"plano\".") }
        do {
            return try plans.load(id: id)
        } catch {
            throw ToolboxError("Não há um plano com esse identificador, ou ele não pode ser lido.")
        }
    }

    private func save(_ plan: Plan) throws -> Plan {
        try checkIsOpen()
        guard limits.countPlan() else { throw ToolboxError("Planos demais nesta conversa. Comece outra.") }
        do {
            return try plans.saveNew(plan)
        } catch {
            throw ToolboxError("O plano não pôde ser salvo na pasta da Faxina.")
        }
    }

    /// What is still there, in a folder the person chose and does not protect, largest first.
    /// The plan is a file: it may be old, or changed by someone.
    private func tellable(_ plan: Plan, _ config: Config) throws -> [Candidate] {
        let check = check(config)
        let names = Dictionary(config.rules.map { ($0.id, $0.match.dirName) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return try plan.candidates
            .filter {
                try Task.checkCancellation()
                let url = URL(fileURLWithPath: $0.path)
                guard let name = names[$0.ruleID], url.lastPathComponent == name, RootScope.isPlain($0.path),
                    $0.id == DependencyScanner.candidateID(ruleID: $0.ruleID, path: $0.path), seen.insert($0.id).inserted
                else { return false }
                return (try? check.check(url)) != nil
            }
            .sorted { ($0.realSize, $1.path) > ($1.realSize, $0.path) }
    }

    private func describe(_ plan: Plan, _ config: Config, from: Int) throws -> JSON {
        let answer = Answer(home: home, rules: config.rules)
        let items = try tellable(plan, config)
        // Any number may come from outside.
        let from = min(from, items.count)
        let total = items.map(\.realSize).cappedSum
        let isWaiting = (try? suggestions.current()) == plan.id
        var result: [String: JSON] = [
            "plano": .string(plan.id),
            "procurado_em": .string(DisplayText.dateTime(plan.createdAt)),
            "total_de_itens": .int(items.count),
            "total_bytes": .int(Int(total)),
            "total": .string("até " + DisplayText.size(total)),
            "itens": .array(items.dropFirst(from).prefix(Self.pageSize).compactMap(answer.item)),
            "para_aplicar": .string(
                plan.origin == nil
                    ? "Este plano é tudo o que foi encontrado. Use montar_plano com os itens que interessam: ele aparece na Faxina."
                    : "Só a pessoa aplica: \(isWaiting ? "na Faxina, em Projetos parados, ou " : "")no Terminal: "
                        + "faxina apply \(plan.id). A Faxina confere tudo de novo e pede confirmação."),
        ]
        if plan.origin == nil {
            result["pastas_que_ficaram_de_fora"] = .int(plan.skipped.count)
            result["pastas_que_nao_foram_lidas"] = .int(plan.skipped.filter { $0.unread == true }.count)
        }
        if from + Self.pageSize < items.count { result["proxima_pagina"] = .int(from + Self.pageSize) }
        let gone = plan.candidates.count - items.count
        if gone > 0 { result["itens_que_nao_valem_mais"] = .int(gone) }
        return .object(result)
    }
}

/// Checked by hand: the schema is only advice to the client.
private struct Arguments {
    private let fields: [String: JSON]

    init(_ json: JSON, allowed: Set<String>) throws {
        fields = json.fields ?? [:]
        guard Set(fields.keys).isSubset(of: allowed) else {
            throw ToolboxError(
                allowed.isEmpty
                    ? "Esta ferramenta não recebe argumentos."
                    : "Argumento desconhecido. Os aceitos são: \(allowed.sorted().joined(separator: ", ")).")
        }
    }

    func text(_ name: String) throws -> String? {
        switch fields[name] {
        case nil, .null: return nil
        case .string(let text): return text
        default: throw ToolboxError("\"\(name)\" precisa ser um texto.")
        }
    }

    func integer(_ name: String) throws -> Int? {
        switch fields[name] {
        case nil, .null: return nil
        case .int(let value): return value
        default: throw ToolboxError("\"\(name)\" precisa ser um número inteiro.")
        }
    }

    func texts(_ name: String) throws -> [String] {
        guard case .array(let list)? = fields[name] else { throw ToolboxError("\"\(name)\" precisa ser uma lista de textos.") }
        return try list.map {
            guard let text = $0.text else { throw ToolboxError("\"\(name)\" precisa ser uma lista de textos.") }
            return text
        }
    }
}
