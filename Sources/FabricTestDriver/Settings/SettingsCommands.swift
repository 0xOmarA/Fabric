internal import ApplicationServices
/// The settings commands: Login Items, an application's notification settings and Do Not Disturb, each one System
/// Settings or Control Center session, journaled before the change and applied without journaling when `restoreAll`
/// puts a value back.
enum SettingsCommands {
    /// `readLoginItem`.
    static func readLoginItem(names: [String], deadline: Deadline) -> DriverResult {
        SystemSettingsUI.withPane(SystemSettingsUI.loginItemsPane, deadline: deadline) { window in
            guard let row = SystemSettingsUI.row(named: names, in: window, deadline: deadline) else {
                return .notFound(what: "a background item named one of \(names)")
            }
            return row.observation.map { .loginItem(observation: $0) }
                ?? .failed(reason: "the switch of \(row.name) cannot be read")
        }
    }

    /// `setLoginItem`.
    static func setLoginItem(
        names: [String], state: SwitchState, deadline: Deadline, journal: SettingsJournal?
    ) -> DriverResult {
        SystemSettingsUI.withPane(SystemSettingsUI.loginItemsPane, deadline: deadline) { window in
            guard let row = SystemSettingsUI.row(named: names, in: window, deadline: deadline) else {
                return .notFound(what: "a background item named one of \(names)")
            }
            if let failure = journalCurrent(row, journal: journal, as: { .loginItem(name: row.name, state: $0) }) {
                return failure
            }
            let outcome = SystemSettingsUI.set(row, to: state, deadline: deadline)
            guard outcome.failure == nil, let observation = row.observation else {
                return outcome.failure ?? .failed(reason: "the switch of \(row.name) cannot be read")
            }
            return .loginItem(observation: observation)
        }
    }

    /// `setNotificationSetting`.
    static func setNotificationSetting(
        app: AppReference, setting: NotificationSetting, deadline: Deadline, journal: SettingsJournal?
    ) -> DriverResult {
        SystemSettingsUI.withPane(SystemSettingsUI.notificationsPane(of: app.bundleIdentifier), deadline: deadline) { window in
            guard SystemSettingsUI.notificationPage(of: app, in: window, deadline: deadline) != nil else {
                return .notFound(what: "the Notifications page of \(app.name)")
            }
            return switch setting {
            case .allowNotifications(let state), .showInNotificationCenter(let state), .playSound(let state):
                setSwitch(app: app, setting: setting, to: state, in: window, deadline: deadline, journal: journal)
            case .alertStyle(let style):
                setAlertStyle(app: app, to: style, in: window, deadline: deadline, journal: journal)
            }
        }
    }

    /// One switch of a Notifications page.
    private static func setSwitch(
        app: AppReference, setting: NotificationSetting, to state: SwitchState, in window: AXNode, deadline: Deadline,
        journal: SettingsJournal?
    ) -> DriverResult {
        let labels = SystemSettingsUI.labels(of: setting)
        guard let row = SystemSettingsUI.row(named: labels, in: window, deadline: deadline) else {
            return .notFound(what: "the setting \(labels) of \(app.name)")
        }
        let value: (SwitchState) -> SettingValue = { .notification(app: app, setting: setting.with($0)) }
        if let failure = journalCurrent(row, journal: journal, as: value) {
            return failure
        }
        let outcome = SystemSettingsUI.set(row, to: state, deadline: deadline)
        guard case .changed(let previous, let current) = outcome else {
            return outcome.failure ?? .failed(reason: "\(outcome)")
        }
        return .changed(change: SettingChange(previous: value(previous), current: value(current)))
    }

    /// The alert style of a Notifications page.
    private static func setAlertStyle(
        app: AppReference, to style: AlertStyle, in window: AXNode, deadline: Deadline, journal: SettingsJournal?
    ) -> DriverResult {
        guard let control = deadline.poll({ SystemSettingsUI.alertStyle(in: window) }) else {
            return .notFound(what: "the alert style of \(app.name)")
        }
        let previous = SettingValue.notification(app: app, setting: .alertStyle(control.current))
        do {
            try journal?.record(previous)
        } catch {
            return .failed(reason: "the journal cannot be written: \(error)")
        }
        guard control.current == style || control.choose(style) else {
            return .failed(reason: "the alert style control refused \(style)")
        }
        let current = deadline.capped(atMilliseconds: 4000).poll {
            SystemSettingsUI.alertStyle(in: window).flatMap { $0.current == style ? $0.current : nil }
        }
        guard let current else {
            return .timedOut(stage: "waiting for the alert style to become \(style)")
        }
        return .changed(change: SettingChange(previous: previous, current: .notification(app: app, setting: .alertStyle(current))))
    }

    /// `removeNotificationSettings`: presses a removal button if the page has one, else reports that macOS offers none.
    static func removeNotificationSettings(app: AppReference, deadline: Deadline) -> DriverResult {
        SystemSettingsUI.withPane(SystemSettingsUI.notificationsPane(of: app.bundleIdentifier), deadline: deadline) { window in
            _ = SystemSettingsUI.notificationPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 6000))
            guard let button = SystemSettingsUI.removalButton(in: window) else {
                return .removal(outcome: .notOffered)
            }
            guard button.perform("AXPress") == .success else {
                return .failed(reason: "the removal button refused the press")
            }
            let confirmation = deadline.capped(atMilliseconds: 3000).poll { SystemSettingsUI.removalButton(in: window) }
            _ = confirmation?.perform("AXPress")
            return .removal(outcome: .removed)
        }
    }

    /// `setFocus`.
    static func setFocus(_ state: SwitchState, deadline: Deadline, journal: SettingsJournal?) -> DriverResult {
        let outcome = ControlCenterUI.setFocus(state, deadline: deadline)
        guard case .changed(let previous, let current) = outcome else {
            return outcome.failure ?? .failed(reason: "\(outcome)")
        }
        do {
            try journal?.record(.focus(state: previous))
        } catch {
            return .failed(reason: "Do Not Disturb changed but the journal cannot be written: \(error)")
        }
        return .changed(change: SettingChange(previous: .focus(state: previous), current: .focus(state: current)))
    }

    /// Puts one journaled value back, without journaling it again.
    static func apply(_ value: SettingValue, deadline: Deadline) -> DriverResult {
        switch value {
        case .loginItem(let name, let state):
            setLoginItem(names: [name], state: state, deadline: deadline, journal: nil)
        case .notification(let app, let setting):
            setNotificationSetting(app: app, setting: setting, deadline: deadline, journal: nil)
        case .focus(let state):
            setFocus(state, deadline: deadline, journal: nil)
        }
    }

    /// Journals the row's current state before it is changed; the failure to answer when that is impossible.
    private static func journalCurrent(
        _ row: SettingsRow, journal: SettingsJournal?, as value: (SwitchState) -> SettingValue
    ) -> DriverResult? {
        guard let journal else {
            return nil
        }
        guard let current = row.toggle.switchState else {
            return .failed(reason: "the switch of \(row.name) cannot be read")
        }
        do {
            try journal.record(value(current))
            return nil
        } catch {
            return .failed(reason: "the journal cannot be written: \(error)")
        }
    }
}

/// Switch settings with another state.
extension NotificationSetting {
    /// The same switch setting with another state; the alert style keeps its own value.
    func with(_ state: SwitchState) -> NotificationSetting {
        switch self {
        case .allowNotifications: .allowNotifications(state)
        case .showInNotificationCenter: .showInNotificationCenter(state)
        case .playSound: .playSound(state)
        case .alertStyle: self
        }
    }
}
