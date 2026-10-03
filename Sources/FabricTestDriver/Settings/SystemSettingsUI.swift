internal import AppKit

/// System Settings, driven through its Accessibility tree: Login Items & Extensions ("Allow in the Background") and an
/// application's page under Notifications.
///
/// Every session opens one pane by its `x-apple.systempreferences:` URL and ends by quitting System Settings, whatever
/// the outcome, so no test leaves it open. Rows are found by their visible name: a switch whose own label is the name,
/// else the nearest switch in an ancestor of a static text showing the name. A switch is toggled only when its state
/// differs from the one asked for, and the new state is read back. A row or page that is missing counts as absent only
/// when the pane shows one of its own landmark texts, so a pane that did not load is a failure, never an absence.
enum SystemSettingsUI {
    /// System Settings' bundle identifier.
    static let bundleIdentifier = "com.apple.systempreferences"

    /// The Login Items & Extensions pane.
    static let loginItemsPane = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

    /// Texts the Login Items & Extensions pane shows once it has loaded its lists.
    static let loginItemsLandmarks = ["Allow in the Background", "Open at Login"]

    /// Texts the Notifications pane shows once it has loaded its list of applications.
    static let notificationsLandmarks = ["Application Notifications", "Show previews"]

    /// The labels of the "Allow notifications" switch, which only an application's page has.
    static let allowNotificationsLabels = ["Allow notifications", "Allow Notifications"]

    /// The Notifications page of one application.
    static func notificationsPane(of bundleIdentifier: String) -> String {
        "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleIdentifier)"
    }

    /// Opens `pane`, hands its window to `body` and quits System Settings afterwards.
    static func withPane(_ pane: String, deadline: Deadline, _ body: (AXNode) -> DriverResult) -> DriverResult {
        defer { quit() }
        guard let url = URL(string: pane), NSWorkspace.shared.open(url) else {
            return .failed(reason: "System Settings did not open \(pane)")
        }
        let window = deadline.poll {
            AXNode.application(bundleIdentifier: bundleIdentifier)?.windows.first {
                !$0.descendants(maxDepth: 6, limit: 50, within: deadline).isEmpty
            }
        }
        guard let window else {
            return .timedOut(stage: "waiting for the System Settings window of \(pane)")
        }
        return body(window)
    }

    /// Quits System Settings and waits up to three seconds for it to end.
    static func quit() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        running.forEach { $0.terminate() }
        _ = Deadline.after(milliseconds: 3000).poll { running.allSatisfy(\.isTerminated) ? true : nil }
    }

    /// The row of the first of `names` that has a switch, waiting for the pane to load it. Each attempt walks the
    /// window once, keeping the switches and static texts with the texts they show (`RowCandidate`), so choosing among
    /// them reads nothing more from System Settings.
    static func row(named names: [String], in window: AXNode, deadline: Deadline) -> SettingsRow? {
        deadline.poll {
            let candidates = window.descendants(maxDepth: 24, limit: 8000, within: deadline)
                .compactMap(RowCandidate.init)
            return names.lazy.compactMap { row(named: $0, among: candidates, within: deadline) }.first
        }
    }

    /// The row of `name` among `candidates`: a switch labelled `name`, else the nearest switch in one of the four
    /// closest ancestors of a static text showing `name`, each ancestor read only while `deadline` has not passed.
    private static func row(
        named name: String, among candidates: [RowCandidate], within deadline: Deadline
    ) -> SettingsRow? {
        let named = candidates.filter { $0.texts.contains { TextMatch.equals($0, name) } }
        if let labelled = named.first(where: { $0.kind == .labelledSwitch }) {
            return SettingsRow(name: name, container: labelled.node.parent ?? labelled.node, toggle: labelled.node)
        }
        return named.until(deadline).filter { $0.kind == .label }.compactMap { label in
            sequence(first: label.node) { $0.parent }.until(deadline).dropFirst().prefix(4).compactMap { ancestor in
                ancestor.descendants(maxDepth: 4, limit: 200, within: deadline).first(where: isSwitch).map {
                    SettingsRow(name: name, container: ancestor, toggle: $0)
                }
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

    /// Whether some element of `window`, at any depth the walk reaches, shows exactly `text` now.
    static func showsExactly(_ text: String, in window: AXNode, within deadline: Deadline) -> Bool {
        window.descendants(maxDepth: 24, limit: 8000, within: deadline).contains { node in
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
        guard let previous = row.toggle.switchState else {
            return .unreadable(row.name)
        }
        guard previous != desired else {
            return .changed(previous: previous, current: previous)
        }
        guard row.toggle.perform("AXPress") == .success else {
            return .refused(row.name)
        }
        let current = deadline.capped(atMilliseconds: 4000).poll { row.toggle.switchState == desired ? desired : nil }
        return current.map { .changed(previous: previous, current: $0) } ?? .unchanged(row.name)
    }

    /// Finds the page of `app` in the Notifications pane: through the deep link, else by pressing its entry in the
    /// list. The page is confirmed by its "Allow notifications" switch and the application's name; an application the
    /// loaded list does not show is `absent`.
    static func notificationPage(of app: AppReference, in window: AXNode, deadline: Deadline) -> PageLookup {
        if let direct = confirmedPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 4000)) {
            return .found(direct)
        }
        let named = window.descendants(maxDepth: 24, limit: 8000, within: deadline).compactMap { node in
            node.ownTexts.contains { TextMatch.equals($0, app.name) } ? ListEntry(node: node, role: node.role) : nil
        }
        let entry = named.first { $0.role != "AXStaticText" }?.node ?? named.first?.node.parent
        guard let entry else {
            return shows(anyOf: notificationsLandmarks, in: window, deadline: deadline) ? .absent : .notLoaded
        }
        _ = entry.perform("AXPress")
        return confirmedPage(of: app, in: window, deadline: deadline.capped(atMilliseconds: 6000)).map(PageLookup.found)
            ?? .notLoaded
    }

    /// The "Allow notifications" row, if the window shows it together with the application's name.
    private static func confirmedPage(of app: AppReference, in window: AXNode, deadline: Deadline) -> SettingsRow? {
        row(named: allowNotificationsLabels, in: window, deadline: deadline).flatMap { row in
            showsExactly(app.name, in: window, within: deadline.capped(atMilliseconds: 2000)) ? row : nil
        }
    }

    /// The labels of each switch-like notification setting.
    static func labels(of setting: NotificationSetting) -> [String] {
        switch setting {
        case .allowNotifications: allowNotificationsLabels
        case .showInNotificationCenter: ["Show in Notification Center"]
        case .playSound: ["Play sound for notifications", "Play sound for notification"]
        case .alertStyle: []
        }
    }

    /// The alert style shown on the page: a selected radio button, or a pop-up button's value. One walk of the window
    /// keeps every radio button and pop-up button with the state and texts it shows (`AlertStyleCandidate`), so the
    /// choice among them reads nothing more from System Settings.
    static func alertStyle(in window: AXNode, within deadline: Deadline) -> AlertStyleControl? {
        let candidates = window.descendants(maxDepth: 24, limit: 8000, within: deadline)
            .compactMap(AlertStyleCandidate.init)
        let radios = candidates.compactMap(\.radio)
        if let style = radios.first(where: { $0.state == .on })?.style {
            return AlertStyleControl(current: style, choose: { target, _ in
                radios.first { $0.style == target }?.node.perform("AXPress") == .success
            })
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
    /// The name that matched.
    let name: String
    /// The element holding the row's texts and icon.
    let container: AXNode
    /// The switch or checkbox.
    let toggle: AXNode

    /// The row as `readLoginItem` reports it.
    func observation(within deadline: Deadline) -> LoginItemObservation? {
        guard let state = toggle.switchState else {
            return nil
        }
        let image = container.descendants(maxDepth: 4, limit: 200, within: deadline).first { $0.role == "AXImage" }
        return LoginItemObservation(
            matchedName: name, texts: container.allTexts(maxDepth: 4, within: deadline),
            icon: image.map { .image(description: $0.label ?? $0.title ?? "") } ?? .absent, state: state)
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

/// An element of the Notifications list showing an application's name, with its role read in the same walk.
private struct ListEntry {
    /// The element.
    let node: AXNode
    /// Its `AXRole`.
    let role: String?
}

/// A control of a Notifications page that can show the alert style, read in the walk that found it.
private enum AlertStyleCandidate {
    /// A radio button labelled with a style, with its selection state.
    case radio(StyleRadio)
    /// A pop-up button whose value is a style.
    case popUp(StylePopUp)

    /// The candidate `node` is, or nothing when it is no radio button or pop-up button showing a style.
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
        default:
            return nil
        }
    }

    /// The radio button, if this is one.
    var radio: StyleRadio? {
        switch self {
        case .radio(let radio): radio
        case .popUp: nil
        }
    }

    /// The pop-up button, if this is one.
    var popUp: StylePopUp? {
        switch self {
        case .radio: nil
        case .popUp(let popUp): popUp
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
    /// The label of this style.
    fileprivate var label: String {
        switch self {
        case .none: "None"
        case .banners: "Banners"
        case .alerts: "Alerts"
        }
    }

    /// The style whose label is one of `texts`, if any.
    fileprivate static func shown(in texts: [String]) -> AlertStyle? {
        [AlertStyle.none, .banners, .alerts].first { style in texts.contains { TextMatch.equals($0, style.label) } }
    }
}
