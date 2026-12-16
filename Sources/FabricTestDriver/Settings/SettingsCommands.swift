internal import ApplicationServices
internal import FabricTestChannel

/// The settings commands: Login Items, an application's notification settings and Do Not Disturb, each one System
/// Settings or Control Center session, journaled before the change and applied without journaling when `restoreAll`
/// puts a value back.
///
/// `notFound` means only that the pane loaded and the background item or the application's Notifications page is not in
/// it; a setting missing from a page that exists, a pane that did not load and a Focus module that cannot be read are
/// `failed` or `timedOut`, so `restoreAll` drops an entry only when its target is really gone.
enum SettingsCommands {
    /// `readLoginItem`.
    static func readLoginItem(names: [String], deadline: Deadline) -> DriverResult {
        SystemSettingsUI.withPane(
            SystemSettingsUI.loginItemsPane, deadline: deadline, readyWhen: SystemSettingsUI.showsLoginItems
        ) { window in
            guard let row = SystemSettingsUI.loginItemRow(named: names, in: window, deadline: deadline.capped(atMilliseconds: 15000)) else {
                return SystemSettingsUI.missingRow(
                    names, in: window, landmarks: SystemSettingsUI.loginItemsLandmarks, deadline: deadline)
            }
            return row.observation(within: deadline).map { .loginItem(observation: $0) }
                ?? .failed(reason: "the switch of \(row.name) cannot be read")
        }
    }

    /// `setLoginItem`.
    static func setLoginItem(
        names: [String], state: SwitchState, deadline: Deadline, journal: SettingsJournal?
    ) -> DriverResult {
        SystemSettingsUI.withPane(
            SystemSettingsUI.loginItemsPane, deadline: deadline, readyWhen: SystemSettingsUI.showsLoginItems
        ) { window in
            guard let row = SystemSettingsUI.loginItemRow(named: names, in: window, deadline: deadline.capped(atMilliseconds: 15000)) else {
                return SystemSettingsUI.missingRow(
                    names, in: window, landmarks: SystemSettingsUI.loginItemsLandmarks, deadline: deadline)
            }
            if let failure = journalCurrent(row, journal: journal, as: { .loginItem(name: row.name, state: $0) }) {
                return failure
            }
            let outcome = SystemSettingsUI.set(row, to: state, deadline: deadline)
            guard outcome.failure == nil, let observation = row.observation(within: deadline) else {
                return outcome.failure ?? .failed(reason: "the switch of \(row.name) cannot be read")
            }
            return .loginItem(observation: observation)
        }
    }

    /// `setNotificationSetting`.
    static func setNotificationSetting(
        app: AppReference, setting: NotificationSetting, deadline: Deadline, journal: SettingsJournal?
    ) -> DriverResult {
        SystemSettingsUI.withPane(
            SystemSettingsUI.notificationsPane(of: app.bundleIdentifier), deadline: deadline,
            readyWhen: SystemSettingsUI.showsNotifications
        ) { window in
            switch SystemSettingsUI.notificationPage(of: app, in: window, deadline: deadline) {
            case .absent:
                return .notFound(what: "the Notifications page of \(app.name)")
            case .notLoaded:
                return .timedOut(stage: "waiting for the Notifications page of \(app.name)")
            case .found:
                return switch setting {
                case .allowNotifications(let state), .showInNotificationCenter(let state), .playSound(let state):
                    setSwitch(app: app, setting: setting, to: state, in: window, deadline: deadline, journal: journal)
                case .alertStyle(let style):
                    setAlertStyle(app: app, to: style, in: window, deadline: deadline, journal: journal)
                }
            }
        }
    }

    /// One switch of a Notifications page.
    private static func setSwitch(
        app: AppReference, setting: NotificationSetting, to state: SwitchState, in window: AXNode, deadline: Deadline,
        journal: SettingsJournal?
    ) -> DriverResult {
        let identifiers = SystemSettingsUI.identifiers(of: setting)
        let labels = SystemSettingsUI.labels(of: setting)
        guard
            let row = SystemSettingsUI.row(
                identifiedBy: identifiers, labels: labels, in: window, deadline: deadline.capped(atMilliseconds: 6000))
        else {
            return .failed(reason: "the Notifications page of \(app.name) has no switch \(identifiers) or named one of \(labels)")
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
        let controlDeadline = deadline.capped(atMilliseconds: 6000)
        guard let control = controlDeadline.poll({ SystemSettingsUI.alertStyle(in: window, within: controlDeadline) }) else {
            return .failed(reason: "the Notifications page of \(app.name) shows no alert style")
        }
        let previous = SettingValue.notification(app: app, setting: .alertStyle(control.current))
        if let failure = record(previous, in: journal) {
            return failure
        }
        guard control.current == style || control.choose(style, deadline) else {
            return .failed(reason: "the alert style control refused \(style)")
        }
        let readBack = deadline.capped(atMilliseconds: 4000)
        let current = readBack.poll {
            SystemSettingsUI.alertStyle(in: window, within: readBack).flatMap { $0.current == style ? $0.current : nil }
        }
        guard let current else {
            return .timedOut(stage: "waiting for the alert style to become \(style)")
        }
        return .changed(change: SettingChange(previous: previous, current: .notification(app: app, setting: .alertStyle(current))))
    }

    /// `removeNotificationSettings`: on the confirmed page of `app` only, presses the page's removal button, confirms
    /// the sheet or dialog that follows, and answers `removed` only once the application's name has left the window.
    static func removeNotificationSettings(app: AppReference, deadline: Deadline) -> DriverResult {
        SystemSettingsUI.withPane(
            SystemSettingsUI.notificationsPane(of: app.bundleIdentifier), deadline: deadline,
            readyWhen: SystemSettingsUI.showsNotifications
        ) { window in
            let row: SettingsRow
            switch SystemSettingsUI.notificationPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 10000)) {
            case .found(let page):
                row = page
            case .absent:
                return .notFound(what: "the Notifications page of \(app.name)")
            case .notLoaded:
                return .timedOut(stage: "waiting for the Notifications page of \(app.name)")
            }
            guard let page = SystemSettingsUI.pageContent(of: row) else {
                return .failed(reason: "the Notifications page of \(app.name) has no scroll area to look for a removal button in")
            }
            guard let button = SystemSettingsUI.removalButton(in: page, within: deadline) else {
                return .removal(outcome: .notOffered)
            }
            guard button.perform("AXPress") == .success else {
                return .failed(reason: "the removal button refused the press")
            }
            let confirmation = SystemSettingsUI.confirmationButton(after: window, deadline: deadline.capped(atMilliseconds: 3000))
            if let confirmation, confirmation.perform("AXPress") != .success {
                return .failed(reason: "the confirmation of the removal refused the press")
            }
            let verification = deadline.capped(atMilliseconds: 6000)
            let gone = verification.poll {
                let shown = SystemSettingsUI.showsExactly(app.name, in: window, within: verification)
                return shown || verification.hasPassed ? nil : true
            }
            return gone == nil
                ? .failed(reason: "\(app.name) is still shown after its removal was pressed")
                : .removal(outcome: .removed)
        }
    }

    /// `readFocus`: which Focus the Focus list shows, changing nothing.
    static func readFocus(deadline: Deadline) -> DriverResult {
        ControlCenterUI.withFocusList(deadline: deadline) { list in
            switch list.reading() {
            case .unreadable: .failed(reason: "the Focus list's state cannot be read")
            case .state(let state): .focus(observation: .state(state))
            case .otherFocus(let name): .focus(observation: .otherFocusActive(name: name))
            }
        }
    }

    /// `setFocus`: reads the Focus, journals it, then presses the Do Not Disturb toggle of the Focus list; refuses
    /// while a Focus other than Do Not Disturb is active, which is the owner's and is left as it is.
    static func setFocus(_ desired: FocusState, deadline: Deadline, journal: SettingsJournal?) -> DriverResult {
        ControlCenterUI.withFocusList(deadline: deadline) { list in
            switch list.reading() {
            case .unreadable:
                return .failed(reason: "the Focus list's state cannot be read")
            case .otherFocus(let name):
                return .failed(reason: "a Focus other than Do Not Disturb is active (\(name)); it is left as it is")
            case .state(let previous) where previous == desired:
                return .changed(change: SettingChange(previous: .focus(state: previous), current: .focus(state: previous)))
            case .state(let previous):
                return pressDoNotDisturb(in: list, from: previous, to: desired, deadline: deadline, journal: journal)
            }
        }
    }

    /// Journals `previous`, presses the Do Not Disturb toggle and reads the outcome back.
    private static func pressDoNotDisturb(
        in list: FocusList, from previous: FocusState, to desired: FocusState, deadline: Deadline,
        journal: SettingsJournal?
    ) -> DriverResult {
        guard let toggle = list.doNotDisturb?.toggle else {
            return .failed(reason: "the Focus list shows no \(ControlCenterUI.doNotDisturb) toggle")
        }
        if let failure = record(.focus(state: previous), in: journal) {
            return failure
        }
        guard toggle.perform("AXPress") == .success else {
            return .failed(reason: "the \(ControlCenterUI.doNotDisturb) toggle refused the press")
        }
        let readBack = deadline.capped(atMilliseconds: 4000)
        let reached = readBack.poll { () -> FocusReading? in
            let reading = list.reading()
            return reading == .state(previous) || reading == .unreadable ? nil : reading
        }
        switch reached {
        case .state(let current):
            return .changed(change: SettingChange(previous: .focus(state: previous), current: .focus(state: current)))
        case .otherFocus(let name):
            return .failed(reason: "pressing \(ControlCenterUI.doNotDisturb) showed another Focus as active (\(name))")
        case .unreadable, nil:
            return .timedOut(stage: "waiting for the Focus list to show \(desired)")
        }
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
        case .display(let setting):
            DisplaySettingsUI.set(setting, deadline: deadline, journal: nil)
        }
    }

    /// Journals the row's current state before it is changed; the failure to answer when that is impossible.
    private static func journalCurrent(
        _ row: SettingsRow, journal: SettingsJournal?, as value: (SwitchState) -> SettingValue
    ) -> DriverResult? {
        guard journal != nil else {
            return nil
        }
        guard let current = row.toggle.switchState else {
            return .failed(reason: "the switch of \(row.name) cannot be read")
        }
        return record(value(current), in: journal)
    }

    /// Records `previous` in `journal` (nothing without one, as when restoring); the failure to answer when the journal
    /// cannot be written, so nothing changes unjournaled.
    static func record(_ previous: SettingValue, in journal: SettingsJournal?) -> DriverResult? {
        do {
            try journal?.record(previous)
            return nil
        } catch {
            return .failed(reason: "the journal cannot be written, so nothing was changed: \(error)")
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
