internal import AppKit
internal import FabricTestChannel

/// System Settings, driven through its Accessibility tree: Login Items & Extensions ("Background App Activity", once
/// "Allow in the Background") and an application's page under Notifications.
///
/// Every session opens one pane by its `x-apple.systempreferences:` URL, waits until a window of System Settings shows
/// what that pane is known by (re-reading the windows on every attempt, because the window System Settings shows while
/// it loads is not always the one it ends with), and ends by quitting System Settings, whatever the outcome, so no test
/// leaves it open.
///
/// Switches are found by their `AXIdentifier` first (macOS 27: `background-switch-<name>` in Login Items,
/// `allow-notifications`, `notification-presence-notificationCenter` and `play-sounds-toggle` on a Notifications page).
/// Both panes lay several rows out as siblings of one group, so a switch is never chosen by nearness to a label alone:
/// the label fallback, kept for interfaces without identifiers, accepts only an ancestor of the label that holds
/// exactly one switch. A switch is toggled only when its state differs from the one asked for, and the new state is
/// read back. A row or page that is missing counts as absent only when the pane shows one of its own landmark texts, so
/// a pane that did not load is a failure, never an absence.
enum SystemSettingsUI {
    /// System Settings' bundle identifier.
    static let bundleIdentifier = "com.apple.systempreferences"

    /// The Login Items & Extensions pane.
    static let loginItemsPane = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

    /// Texts the Login Items & Extensions pane shows once it has loaded its lists.
    static let loginItemsLandmarks = ["Background App Activity", "Allow in the Background", "Open at Login"]

    /// The identifier prefix of a background item's switch in Login Items & Extensions; the item's name follows it.
    static let backgroundSwitchPrefix = "background-switch-"

    /// Texts the Notifications pane shows once it has loaded its list of applications.
    static let notificationsLandmarks = ["Application Notifications", "Show previews"]

    /// The labels of the "Allow notifications" switch, which only an application's page has.
    static let allowNotificationsLabels = ["Allow notifications", "Allow Notifications"]

    /// The identifier of the "Allow notifications" switch.
    static let allowNotificationsIdentifier = "allow-notifications"

    /// The identifiers of the "Desktop" presence checkbox of a Notifications page (macOS 27 spells it `dektop`).
    static let desktopIdentifiers = ["notification-presence-dektop", "notification-presence-desktop"]

    /// The Notifications page of one application.
    static func notificationsPane(of bundleIdentifier: String) -> String {
        "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleIdentifier)"
    }

    /// Opens `pane`, waits until a System Settings window satisfies `isReady`, hands that window to `body` and quits
    /// System Settings afterwards. Opening the pane activates System Settings, so while the run asks for the built-in
    /// display (`SystemWindowGate`) it opens and quits nothing and answers the gate's refusal.
    static func withPane(
        _ pane: String, deadline: Deadline, readyWhen isReady: (AXNode, Deadline) -> Bool = { _, _ in true },
        _ body: (AXNode) -> DriverResult
    ) -> DriverResult {
        if let refusal = SystemWindowGate.process.refusal(opening: "System Settings (\(pane))") {
            return refusal
        }
        defer { quit() }
        guard let url = URL(string: pane), NSWorkspace.shared.open(url) else {
            return .failed(reason: "System Settings did not open \(pane)")
        }
        let loading = deadline.capped(atMilliseconds: 20000)
        let window = loading.poll {
            AXNode.application(bundleIdentifier: bundleIdentifier)?.windows.until(loading).first { window in
                !window.descendants(maxDepth: 6, limit: 50, within: loading).isEmpty && isReady(window, loading)
            }
        }
        guard let window else {
            return .timedOut(stage: "waiting for a System Settings window to show \(pane)")
        }
        return body(window)
    }

    /// Whether `window` shows Login Items & Extensions: a background item's switch or one of the pane's landmarks.
    static func showsLoginItems(_ window: AXNode, within deadline: Deadline) -> Bool {
        window.descendants(maxDepth: 24, limit: 8000, within: deadline).contains { node in
            (node.identifier ?? "").hasPrefix(backgroundSwitchPrefix)
                || node.ownTexts.contains { text in loginItemsLandmarks.contains { TextMatch.contains(text, $0) } }
        }
    }

    /// Whether `window` shows the Notifications pane: an application's "Allow notifications" switch or one of the
    /// list's landmarks.
    static func showsNotifications(_ window: AXNode, within deadline: Deadline) -> Bool {
        window.descendants(maxDepth: 24, limit: 8000, within: deadline).contains { node in
            node.identifier == allowNotificationsIdentifier
                || node.ownTexts.contains { text in notificationsLandmarks.contains { TextMatch.contains(text, $0) } }
        }
    }

    /// Quits System Settings and waits up to three seconds for it to end.
    static func quit() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        running.forEach { $0.terminate() }
        _ = Deadline.after(milliseconds: 3000).poll { running.allSatisfy(\.isTerminated) ? true : nil }
    }

    /// The Login Items row of the first of `names` that has a background switch, waiting for the pane to list it. The
    /// switch is the one identified `background-switch-<name>` (subrole `AXSwitch`, because a row may also carry a
    /// toggle under the same identifier); its row is the switch with the siblings before it back to the previous switch
    /// (the name, the status icon, the status text). Without such identifiers the label fallback of `row(named:)`
    /// applies.
    static func loginItemRow(named names: [String], in window: AXNode, deadline: Deadline) -> SettingsRow? {
        deadline.poll {
            let switches = Array(
                window.descendants(maxDepth: 24, limit: 8000, within: deadline).compactMap(IdentifiedSwitch.init))
            let identified = names.lazy.compactMap { name in
                switches.first { $0.identifier == backgroundSwitchPrefix + name && $0.subrole == "AXSwitch" }.map {
                    SettingsRow(name: name, members: flatRowMembers(of: $0.node), toggle: $0.node)
                }
            }.first
            return identified ?? labelledRow(named: names, in: window, within: deadline)
        }
    }

    /// The row of the first of `identifiers` (in that order of preference), else of the first of `labels`, waiting for
    /// the pane to show it.
    static func row(
        identifiedBy identifiers: [String], labels: [String], in window: AXNode, deadline: Deadline
    ) -> SettingsRow? {
        deadline.poll {
            let switches = Array(
                window.descendants(maxDepth: 24, limit: 8000, within: deadline).compactMap(IdentifiedSwitch.init))
            let identified = identifiers.lazy.compactMap { identifier in
                switches.first { $0.identifier == identifier }.map {
                    SettingsRow(name: identifier, members: flatRowMembers(of: $0.node), toggle: $0.node)
                }
            }.first
            return identified ?? labelledRow(named: labels, in: window, within: deadline)
        }
    }

    /// The siblings that make up the row of `toggle` in a group of rows laid out side by side: those after the
    /// previous switch, up to `toggle`.
    private static func flatRowMembers(of toggle: AXNode) -> [AXNode] {
        let siblings = toggle.parent?.children ?? []
        guard let position = siblings.firstIndex(of: toggle) else {
            return []
        }
        return Array(siblings[..<position].reversed().prefix { !isSwitch($0) }.reversed())
    }

    /// The row of the first of `names` found by label: a switch labelled with the name, else the switch of the closest
    /// of the four nearest ancestors of a static text showing the name that holds exactly one switch.
    private static func labelledRow(named names: [String], in window: AXNode, within deadline: Deadline) -> SettingsRow? {
        let candidates = Array(window.descendants(maxDepth: 24, limit: 8000, within: deadline).compactMap(RowCandidate.init))
        return names.lazy.compactMap { row(named: $0, among: candidates, within: deadline) }.first
    }

    /// The row of `name` among `candidates`, each ancestor read only while `deadline` has not passed.
    private static func row(
        named name: String, among candidates: [RowCandidate], within deadline: Deadline
    ) -> SettingsRow? {
        let named = candidates.filter { $0.texts.contains { TextMatch.equals($0, name) } }
        if let labelled = named.first(where: { $0.kind == .labelledSwitch }) {
            return SettingsRow(name: name, members: [], toggle: labelled.node)
        }
        return named.until(deadline).filter { $0.kind == .label }.compactMap { label in
            sequence(first: label.node) { $0.parent }.until(deadline).dropFirst().prefix(4).compactMap { ancestor in
                let switches = Array(ancestor.descendants(maxDepth: 4, limit: 200, within: deadline).filter(isSwitch).prefix(2))
                return switches.count == 1 ? SettingsRow(name: name, members: [ancestor], toggle: switches[0]) : nil
            }.first
        }.first
    }

    /// Whether `node` is a switch or checkbox.
    static func isSwitch(_ node: AXNode) -> Bool {
        node.role == "AXCheckBox" || node.subrole == "AXSwitch" || node.role == "AXSwitch"
    }

    /// Whether some element of `window` shows one of `landmarks`, waiting up to four seconds for one to appear.
    static func shows(anyOf landmarks: [String], in window: AXNode, deadline: Deadline) -> Bool {
        let landmarkDeadline = deadline.capped(atMilliseconds: 4000)
        return landmarkDeadline.poll {
            window.descendants(maxDepth: 24, limit: 8000, within: landmarkDeadline).contains { node in
                node.ownTexts.contains { text in landmarks.contains { TextMatch.contains(text, $0) } }
            } ? true : nil
        } ?? false
    }

    /// Whether `window`'s title or some element of it, at any depth the walk reaches, shows exactly `text` now.
    static func showsExactly(_ text: String, in window: AXNode, within deadline: Deadline) -> Bool {
        TextMatch.equals(window.title ?? "", text)
            || window.descendants(maxDepth: 24, limit: 8000, within: deadline).contains { node in
                node.ownTexts.contains { TextMatch.equals($0, text) }
            }
    }

    /// The answer when no row named one of `names` was found: `notFound` when the pane shows one of `landmarks` (the
    /// row does not exist), `timedOut` when it does not (the pane never loaded, or its texts changed).
    static func missingRow(_ names: [String], in window: AXNode, landmarks: [String], deadline: Deadline) -> DriverResult {
        shows(anyOf: landmarks, in: window, deadline: deadline)
            ? .notFound(what: "a row named one of \(names)")
            : .timedOut(stage: "waiting for the pane to show one of \(landmarks) while looking for \(names)")
    }

    /// Sets `row`'s switch to `desired` and reads the state back.
    static func set(_ row: SettingsRow, to desired: SwitchState, deadline: Deadline) -> SwitchOutcome {
        set(row.toggle, named: row.name, to: desired, deadline: deadline)
    }

    /// Sets the switch `toggle` to `desired` and reads the state back.
    static func set(_ toggle: AXNode, named name: String, to desired: SwitchState, deadline: Deadline) -> SwitchOutcome {
        guard let previous = toggle.switchState else {
            return .unreadable(name)
        }
        guard previous != desired else {
            return .changed(previous: previous, current: previous)
        }
        guard toggle.perform("AXPress") == .success else {
            return .refused(name)
        }
        let current = deadline.capped(atMilliseconds: 4000).poll { toggle.switchState == desired ? desired : nil }
        return current.map { .changed(previous: previous, current: $0) } ?? .unchanged(name)
    }

    /// Finds the page of `app` in the Notifications pane: through the deep link, else by pressing its entry in the
    /// list (a button whose label is the application's name, or starts with it followed by a comma and its settings).
    /// The page is confirmed by its "Allow notifications" switch and the application's name; an application the loaded
    /// list does not show is `absent`.
    static func notificationPage(of app: AppReference, in window: AXNode, deadline: Deadline) -> PageLookup {
        if let direct = confirmedPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 4000)) {
            return .found(direct)
        }
        let entry = window.descendants(maxDepth: 24, limit: 8000, within: deadline).first { node in
            node.role == "AXButton" && node.ownTexts.contains { text in
                TextMatch.equals(text, app.name) || TextMatch.hasPrefix(text, "\(app.name),")
            }
        }
        guard let entry else {
            return shows(anyOf: notificationsLandmarks, in: window, deadline: deadline) ? .absent : .notLoaded
        }
        _ = entry.perform("AXPress")
        return confirmedPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 6000)).map(PageLookup.found)
            ?? .notLoaded
    }

    /// The "Allow notifications" row, if the window shows it together with the application's name.
    private static func confirmedPage(of app: AppReference, in window: AXNode, deadline: Deadline) -> SettingsRow? {
        row(identifiedBy: [allowNotificationsIdentifier], labels: allowNotificationsLabels, in: window, deadline: deadline)
            .flatMap { row in
                showsExactly(app.name, in: window, within: deadline.capped(atMilliseconds: 2000)) ? row : nil
            }
    }

    /// The identifiers of each switch-like notification setting.
    static func identifiers(of setting: NotificationSetting) -> [String] {
        switch setting {
        case .allowNotifications: [allowNotificationsIdentifier]
        case .showInNotificationCenter: ["notification-presence-notificationCenter"]
        case .playSound: ["play-sounds-toggle"]
        case .alertStyle: []
        }
    }

    /// The labels of each switch-like notification setting.
    static func labels(of setting: NotificationSetting) -> [String] {
        switch setting {
        case .allowNotifications: allowNotificationsLabels
        case .showInNotificationCenter: ["Show in Notification Center", "Notification Center"]
        case .playSound: ["Play sound for notifications", "Play sound for notification"]
        case .alertStyle: []
        }
    }

    /// The alert style shown on the page. macOS 27 splits it in two: the "Desktop" presence checkbox (off: nothing is
    /// shown, the "None" of earlier versions) and the `alert-style` radio group ("Temporary" is a banner, "Persistent"
    /// an alert). Earlier versions show a radio button per style or a pop-up button. One walk of the window keeps every
    /// candidate with the state and texts it shows (`AlertStyleCandidate`), so the choice among them reads nothing more
    /// from System Settings.
    static func alertStyle(in window: AXNode, within deadline: Deadline) -> AlertStyleControl? {
        let candidates = Array(
            window.descendants(maxDepth: 24, limit: 8000, within: deadline).compactMap(AlertStyleCandidate.init))
        let radios = candidates.compactMap(\.radio)
        let desktop = candidates.lazy.compactMap(\.desktop).first
        if let selected = radios.first(where: { $0.state == .on })?.style {
            return radioControl(radios: radios, selected: selected, desktop: desktop)
        }
        guard let popUp = candidates.lazy.compactMap(\.popUp).first else {
            return nil
        }
        return AlertStyleControl(current: popUp.style, choose: { target, deadline in
            guard popUp.node.perform("AXPress") == .success else {
                return false
            }
            let menuDeadline = deadline.capped(atMilliseconds: 2000)
            let item = menuDeadline.poll {
                popUp.node.descendants(maxDepth: 4, limit: 100, within: menuDeadline).first {
                    $0.role == "AXMenuItem" && TextMatch.equals($0.title ?? "", target.label)
                }
            }
            return item?.perform("AXPress") == .success
        })
    }

    /// The alert style of a page with a radio button per shown style, and, on macOS 27, the "Desktop" checkbox that
    /// stands for "None".
    private static func radioControl(radios: [StyleRadio], selected: AlertStyle, desktop: AXNode?) -> AlertStyleControl {
        let current: AlertStyle = desktop?.switchState == .off ? .none : selected
        return AlertStyleControl(current: current, choose: { target, deadline in
            let radio = radios.first { $0.style == target }
            switch (target, desktop, radio) {
            case (_, _, .some(let radio)):
                let shown = desktop.map { set($0, named: "Desktop", to: .on, deadline: deadline).failure == nil } ?? true
                return shown && (radio.state == .on || radio.node.perform("AXPress") == .success)
            case (AlertStyle.none, .some(let desktop), nil):
                return set(desktop, named: "Desktop", to: .off, deadline: deadline).failure == nil
            case (.banners, _, nil), (.alerts, _, nil), (AlertStyle.none, nil, nil):
                return false
            }
        })
    }

    /// The labels of buttons that remove an application's notification settings or confirm that removal.
    static let removalLabels = ["Remove", "Delete", "Reset", "Remove from List"]

    /// The scroll area holding an application's page, found upwards from its "Allow notifications" row, so a removal
    /// button is looked for on that page only.
    static func pageContent(of row: SettingsRow) -> AXNode? {
        sequence(first: row.toggle) { $0.parent }.dropFirst().prefix(12).first { $0.role == "AXScrollArea" }
    }

    /// A removal button inside `page`.
    static func removalButton(in page: AXNode, within deadline: Deadline) -> AXNode? {
        page.descendants(maxDepth: 16, limit: 4000, within: deadline).first { node in
            node.role == "AXButton" && node.ownTexts.contains { text in removalLabels.contains { TextMatch.equals(text, $0) } }
        }
    }

    /// The confirming button of a sheet or dialog that appeared after a press: a sheet of `window`, or a System
    /// Settings window other than `window`; `nil` when none appeared before `deadline`.
    static func confirmationButton(after window: AXNode, deadline: Deadline) -> AXNode? {
        let confirmations = removalLabels + ["OK"]
        return deadline.poll {
            let sheets = window.children.filter { $0.role == "AXSheet" }
            let dialogs = AXNode.application(bundleIdentifier: bundleIdentifier)?.windows.filter { $0 != window } ?? []
            return (sheets + dialogs).lazy.compactMap { container in
                container.descendants(maxDepth: 6, limit: 300, within: deadline).first { node in
                    node.role == "AXButton" && node.ownTexts.contains { text in confirmations.contains { TextMatch.equals(text, $0) } }
                }
            }.first
        }
    }
}

/// Where the Notifications pane's lookup of an application ended.
enum PageLookup {
    /// The application's page, confirmed by its "Allow notifications" row.
    case found(SettingsRow)
    /// The list loaded and does not show the application.
    case absent
    /// Neither the page nor a loaded list was seen before the deadline.
    case notLoaded
}

/// A settings row with its switch.
struct SettingsRow {
    /// The name that matched (a row's name, a label or an identifier).
    let name: String
    /// The elements holding the row's texts and icon, besides the switch: the siblings before it in a group of rows
    /// laid out side by side, or the ancestor that holds only this switch.
    let members: [AXNode]
    /// The switch or checkbox.
    let toggle: AXNode

    /// The row as `readLoginItem` reports it.
    func observation(within deadline: Deadline) -> LoginItemObservation? {
        guard let state = toggle.switchState else {
            return nil
        }
        let elements = members.until(deadline).flatMap { [$0] + Array($0.descendants(maxDepth: 4, limit: 200, within: deadline)) }
        let image = elements.first { $0.role == "AXImage" }
        let texts = members.until(deadline).flatMap { $0.allTexts(maxDepth: 4, within: deadline) }
            .reduce(into: [String]()) { unique, text in
                if !unique.contains(text) {
                    unique.append(text)
                }
            }
        return LoginItemObservation(
            matchedName: name, texts: texts, icon: image.map { .image(description: $0.label ?? $0.title ?? "") } ?? .absent,
            state: state)
    }
}

/// The outcome of setting a switch.
enum SwitchOutcome: Equatable {
    /// The switch now shows `current` (equal to `previous` when nothing had to change).
    case changed(previous: SwitchState, current: SwitchState)
    /// The switch's state could not be read.
    case unreadable(String)
    /// The switch refused the press.
    case refused(String)
    /// The press did not change the state in time.
    case unchanged(String)

    /// The driver result of a switch that could not be set.
    var failure: DriverResult? {
        switch self {
        case .changed: nil
        case .unreadable(let name): .failed(reason: "the state of \(name) cannot be read")
        case .refused(let name): .failed(reason: "\(name) refused the press")
        case .unchanged(let name): .timedOut(stage: "waiting for \(name) to change")
        }
    }
}

/// The alert-style control of a Notifications page.
struct AlertStyleControl {
    /// The style shown now.
    let current: AlertStyle
    /// Selects a style, looking for a pop-up menu's item only until the deadline; returns whether the control accepted
    /// it.
    let choose: (AlertStyle, Deadline) -> Bool
}

/// A switch or checkbox of a settings pane with its identifier and subrole, read in the walk that found it.
private struct IdentifiedSwitch {
    /// The element.
    let node: AXNode
    /// Its `AXIdentifier`.
    let identifier: String
    /// Its `AXSubrole`, if any.
    let subrole: String?

    /// The switch `node` is, or nothing when it is no switch or has no identifier.
    init?(_ node: AXNode) {
        guard let identifier = node.identifier, SystemSettingsUI.isSwitch(node) else {
            return nil
        }
        self.node = node
        self.identifier = identifier
        subrole = node.subrole
    }
}

/// A switch or static text of a settings pane with the texts it shows, read in the walk that found it.
private struct RowCandidate {
    /// The element.
    let node: AXNode
    /// What the element can be to a row.
    let kind: Kind
    /// Its own texts.
    let texts: [String]

    /// The candidate `node` is, or nothing when it is neither a switch nor a static text.
    init?(_ node: AXNode) {
        let kind: Kind? = if SystemSettingsUI.isSwitch(node) {
            .labelledSwitch
        } else if node.role == "AXStaticText" {
            .label
        } else {
            nil
        }
        guard let kind else {
            return nil
        }
        self.node = node
        self.kind = kind
        texts = node.ownTexts
    }

    /// What an element can be to a row.
    enum Kind {
        /// A switch, which is the row's toggle when its own label is the row's name.
        case labelledSwitch
        /// A static text, whose ancestors hold the row's toggle when it shows the row's name.
        case label
    }
}

/// A control of a Notifications page that can show the alert style, read in the walk that found it.
private enum AlertStyleCandidate {
    /// A radio button labelled with a style, with its selection state.
    case radio(StyleRadio)
    /// A pop-up button whose value is a style.
    case popUp(StylePopUp)
    /// The "Desktop" presence checkbox of macOS 27, whose off state is the style "None".
    case desktopPresence(AXNode)

    /// The candidate `node` is, or nothing when it is no radio button, pop-up button or "Desktop" checkbox showing a
    /// style.
    init?(_ node: AXNode) {
        switch node.role {
        case "AXRadioButton":
            guard let style = AlertStyle.shown(in: node.ownTexts) else {
                return nil
            }
            self = .radio(StyleRadio(node: node, style: style, state: node.switchState))
        case "AXPopUpButton":
            guard let style = AlertStyle.shown(in: node.textValue.map { [$0] } ?? []) else {
                return nil
            }
            self = .popUp(StylePopUp(node: node, style: style))
        case "AXCheckBox":
            guard let identifier = node.identifier, SystemSettingsUI.desktopIdentifiers.contains(identifier) else {
                return nil
            }
            self = .desktopPresence(node)
        default:
            return nil
        }
    }

    /// The radio button, if this is one.
    var radio: StyleRadio? {
        switch self {
        case .radio(let radio): radio
        case .popUp, .desktopPresence: nil
        }
    }

    /// The pop-up button, if this is one.
    var popUp: StylePopUp? {
        switch self {
        case .popUp(let popUp): popUp
        case .radio, .desktopPresence: nil
        }
    }

    /// The "Desktop" checkbox, if this is it.
    var desktop: AXNode? {
        switch self {
        case .desktopPresence(let node): node
        case .radio, .popUp: nil
        }
    }
}

/// A radio button of the alert style.
private struct StyleRadio {
    /// The element.
    let node: AXNode
    /// The style it is labelled with.
    let style: AlertStyle
    /// Whether it is selected, when readable.
    let state: SwitchState?
}

/// The pop-up button of the alert style.
private struct StylePopUp {
    /// The element.
    let node: AXNode
    /// The style it shows.
    let style: AlertStyle
}

/// The labels System Settings shows for each alert style.
extension AlertStyle {
    /// The label of this style in a pop-up menu.
    fileprivate var label: String {
        switch self {
        case .none: "None"
        case .banners: "Banners"
        case .alerts: "Alerts"
        }
    }

    /// Every label this style is shown with: the names up to macOS 26, and "Temporary" and "Persistent" of macOS 27.
    fileprivate var labels: [String] {
        switch self {
        case .none: ["None"]
        case .banners: ["Banners", "Temporary"]
        case .alerts: ["Alerts", "Persistent"]
        }
    }

    /// The style one of whose labels is one of `texts`, if any.
    fileprivate static func shown(in texts: [String]) -> AlertStyle? {
        [AlertStyle.none, .banners, .alerts].first { style in
            texts.contains { text in style.labels.contains { TextMatch.equals(text, $0) } }
        }
    }
}
