import FaxinaCore
import Foundation
import Observation

/// Takes the alerts to the notifications of macOS, for whoever asked for it.
@MainActor @Observable
public final class NoticesModel {
    /// Asked for only when the person turns the notifications on.
    private(set) var status = Notifier.Status.notAsked
    private(set) var isAsking = false
    private(set) var settings: NoticeSettings
    public var errorMessage: String?

    var quiet: QuietHours {
        get { settings.quiet }
        set {
            settings.quiet = newValue
            preference.save(settings)
        }
    }

    @ObservationIgnored var now: () -> Date = { Date() }
    /// When the scheduled scan that nobody saw finished, if it found something.
    @ObservationIgnored var finishedScan: () -> Date? = { nil }
    /// The last one told. The result does not outlive the app either.
    private var toldScan: Date?

    private let notifier: Notifier
    private let preference: NoticePreference
    private let alerts: AlertsModel
    private var isTelling = false

    init(environment: AppEnvironment, alerts: AlertsModel) {
        notifier = environment.notifier
        preference = environment.noticePreference
        settings = preference.load()
        self.alerts = alerts
        let withdraw = notifier.withdraw
        // One that is no longer true, or that the person already dealt with.
        alerts.onChange = { kinds in withdraw((kinds.isEmpty ? [Self.together] : []) + AlertKind.allCases.filter { !kinds.contains($0) }.map(\.rawValue)) }
    }

    /// The choice may have changed in the system settings.
    func readStatus() async {
        let found = await notifier.status()
        if found != status { status = found }
    }

    func setOn(_ isOn: Bool) async {
        guard !isAsking, isOn != settings.isOn else { return }
        errorMessage = nil
        if isOn {
            isAsking = true
            defer { isAsking = false }
            do {
                let isAllowed = try await notifier.ask()
                await readStatus()
                guard isAllowed else { return }
            } catch {
                await readStatus()
                // Refused by the person is an answer. Anything else needs an explanation.
                if status != .denied { errorMessage = NoticeText.failure }
                return
            }
            // Those are on screen right now.
            alerts.markTold(alerts.untold(now: now()), now: now())
        }
        settings.isOn = isOn
        preference.save(settings)
    }

    /// Asked for by the person, to see how it looks: not subject to the quiet hours.
    func test() async {
        do {
            try await notifier.send(NoticeText.test)
        } catch {
            errorMessage = NoticeText.failure
        }
    }

    /// Once a minute. What comes up in the quiet hours is told when they end, if it is
    /// still there.
    func tell() async {
        guard settings.isOn, !isTelling, !quiet.contains(now()) else { return }
        let kinds = alerts.untold(now: now())
        let scan = finishedScan()
        let hasScan = scan != nil && scan != toldScan
        guard !kinds.isEmpty || hasScan else { return }
        isTelling = true
        defer { isTelling = false }
        await readStatus()
        guard status == .allowed else { return }
        let notice = NoticeText.notice(kinds, hasScan: hasScan)
        do {
            try await notifier.send(notice)
            alerts.markTold(kinds, now: now())
            if hasScan { toldScan = scan }
            // Dismissed, seen or over while it was on its way.
            let left = alerts.visible
            if kinds.allSatisfy({ !left.contains($0) }), !hasScan || finishedScan() == nil {
                notifier.withdraw([notice.id])
            }
        } catch {
            // It stays for the next round.
        }
    }

    /// Someone saw the result of the scheduled scan.
    func withdrawScan() { notifier.withdraw([Self.scan]) }

    nonisolated static let together = "alertas"
    nonisolated static let scan = "agenda"

    /// Where a click on a notification leads.
    nonisolated static func screen(for id: String) -> Screen {
        if let kind = AlertKind(rawValue: id) { return kind.screen }
        return id == scan ? .smartScan : id == NoticeText.test.id ? .settings : .alerts
    }
}

enum NoticeText {
    static let test = Notice(
        id: Notifier.testID, title: "É assim que a Faxina avisa", body: "Um clique abre a tela onde dá para resolver.")
    static let failure =
        "O macOS não aceitou mostrar avisos desta cópia da Faxina. Os alertas continuam na tela Alertas e no painel da barra."

    static func notice(_ kinds: [AlertKind], hasScan: Bool = false) -> Notice {
        if kinds.isEmpty {
            return Notice(
                id: NoticesModel.scan, title: "A verificação agendada terminou",
                body: "Há o que limpar. Nada foi apagado: só você decide.")
        }
        guard let kind = kinds.first, kinds.count == 1, !hasScan else {
            return Notice(
                id: NoticesModel.together, title: "\(kinds.count + (hasScan ? 1 : 0)) alertas esperam por você",
                body: "Abra a Faxina para ver o que fazer.")
        }
        return Notice(id: kind.rawValue, title: AlertText.title(kind), body: body(kind))
    }

    private static func body(_ kind: AlertKind) -> String {
        switch kind {
        case .disk: "Veja o que dá para limpar. Nada é apagado sem você confirmar."
        case .memory: "O Mac pode ficar lento. Veja quem usa mais."
        case .battery: "Veja a capacidade e os ciclos."
        case .trash: "Veja quanto ela ocupa."
        }
    }
}
