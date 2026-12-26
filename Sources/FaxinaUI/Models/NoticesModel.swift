import FaxinaCore
import Foundation
import Observation

/// Takes the alerts to the notifications of macOS, for whoever asked for it.
@MainActor @Observable
public final class NoticesModel {
    /// Asked for only when the person turns the notifications on.
    private(set) var status: Notifier.Status?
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
    private var untoldScan: Date? { finishedScan().flatMap { $0 == toldScan ? nil : $0 } }

    private let notifier: Notifier
    private let preference: NoticePreference
    private let alerts: AlertsModel
    private var isTelling = false

    init(environment: AppEnvironment, alerts: AlertsModel) {
        notifier = environment.notifier
        preference = environment.noticePreference
        settings = preference.load()
        self.alerts = alerts
        alerts.onChange = { [weak self] _ in self?.withdrawOld() }
    }

    /// Those that are no longer true, or that the person already dealt with. Also those
    /// from the last time Faxina was open.
    func withdrawOld() {
        let kinds = alerts.visible
        let hasScan = finishedScan() != nil
        notifier.withdraw(
            AlertKind.allCases.filter { !kinds.contains($0) }.map(\.rawValue)
                + (hasScan ? [] : [Self.scan])
                + (hasScan || kinds.contains(where: \.isUrgent) ? [] : [Self.together]))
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
            guard await ask() else { return }
            // Those are on screen right now.
            alerts.markTold(alerts.visible, sent: false, now: now())
            toldScan = finishedScan()
        }
        settings.isOn = isOn
        preference.save(settings)
        if !isOn { notifier.withdraw(AlertKind.allCases.map(\.rawValue) + [Self.scan, Self.together]) }
    }

    /// Also when macOS forgot the answer, which happens to an app that was built again.
    @discardableResult
    func ask() async -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        errorMessage = nil
        do {
            let isAllowed = try await notifier.ask()
            await readStatus()
            return isAllowed
        } catch {
            await readStatus()
            // Refused by the person is an answer. Anything else needs an explanation.
            if status != .denied { errorMessage = NoticeText.failure }
            return false
        }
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
        // Cleaned on its own screen, for example.
        if let toldScan, finishedScan() != toldScan {
            self.toldScan = nil
            withdrawOld()
        }
        guard settings.isOn, !isTelling, !quiet.contains(now()) else { return }
        guard !alerts.untold(now: now()).isEmpty || untoldScan != nil else { return }
        isTelling = true
        defer { isTelling = false }
        await readStatus()
        // Much may have changed while macOS answered.
        let kinds = alerts.untold(now: now())
        let scan = untoldScan
        guard status == .allowed, settings.isOn, !kinds.isEmpty || scan != nil else { return }
        let notice = NoticeText.notice(kinds, hasScan: scan != nil)
        do {
            try await notifier.send(notice)
            alerts.markTold(kinds, now: now())
            if let scan { toldScan = scan }
            // Dismissed, seen, over or turned off while it was on its way.
            withdrawOld()
            if !settings.isOn { notifier.withdraw([notice.id]) }
        } catch {
            // It stays for the next round.
        }
    }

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
                id: NoticesModel.together, title: "Há alertas esperando por você",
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
