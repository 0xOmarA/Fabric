internal import AppKit

/// System Settings, driven through its Accessibility tree: Login Items & Extensions ("Allow in the Background") and an
/// application's page under Notifications.
///
/// Every session opens one pane by its `x-apple.systempreferences:` URL and ends by quitting System Settings, whatever
/// the outcome, so no test leaves it open. Rows are found by their visible name: a switch whose own label is the name,
/// else the nearest switch in an ancestor of a static text showing the name. A switch is toggled only when its state
/// differs from the one asked for, and the new state is read back.
enum SystemSettingsUI {
    /// System Settings' bundle identifier.
    static let bundleIdentifier = "com.apple.systempreferences"

    /// The Login Items & Extensions pane.
    static let loginItemsPane = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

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
            AXNode.application(bundleIdentifier: bundleIdentifier)?.windows.first { !$0.descendants(maxDepth: 6, limit: 50).isEmpty }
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

    /// The row of the first of `names` that has a switch, waiting for the pane to load it.
    static func row(named names: [String], in window: AXNode, deadline: Deadline) -> SettingsRow? {
        deadline.poll {
            let elements = window.descendants(maxDepth: 24, limit: 8000)
            return names.lazy.compactMap { row(named: $0, among: elements) }.first
        }
    }

    /// The row of `name` among `elements`.
    private static func row(named name: String, among elements: [AXNode]) -> SettingsRow? {
        if let labelled = elements.first(where: { isSwitch($0) && $0.ownTexts.contains { TextMatch.equals($0, name) } }) {
            return SettingsRow(name: name, container: labelled.parent ?? labelled, toggle: labelled)
        }
        let labels = elements.filter { $0.role == "AXStaticText" && $0.ownTexts.contains { TextMatch.equals($0, name) } }
        return labels.lazy.compactMap { label in
            sequence(first: label) { $0.parent }.dropFirst().prefix(4).lazy.compactMap { ancestor in
                ancestor.descendants(maxDepth: 4, limit: 200).first(where: isSwitch).map {
                    SettingsRow(name: name, container: ancestor, toggle: $0)
                }
            }.first
        }.first
    }

    /// Whether `node` is a switch or checkbox.
    static func isSwitch(_ node: AXNode) -> Bool {
        node.role == "AXCheckBox" || node.subrole == "AXSwitch" || node.role == "AXSwitch"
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

    /// Navigates from the Notifications list to the page of `app` when the deep link did not, and returns the "Allow
    /// notifications" row of that page.
    static func notificationPage(of app: AppReference, in window: AXNode, deadline: Deadline) -> SettingsRow? {
        let direct = row(named: ["Allow notifications", "Allow Notifications"], in: window, deadline: deadline.capped(atMilliseconds: 4000))
        if let direct {
            return direct
        }
        let entry = window.descendants(maxDepth: 24, limit: 8000).first { node in
            node.ownTexts.contains { TextMatch.equals($0, app.name) } && node.role != "AXStaticText"
        } ?? window.descendants(maxDepth: 24, limit: 8000).first { node in
            node.ownTexts.contains { TextMatch.equals($0, app.name) }
        }.flatMap(\.parent)
        _ = entry?.perform("AXPress")
        return row(named: ["Allow notifications", "Allow Notifications"], in: window, deadline: deadline)
    }

    /// The labels of each switch-like notification setting.
    static func labels(of setting: NotificationSetting) -> [String] {
        switch setting {
        case .allowNotifications: ["Allow notifications", "Allow Notifications"]
        case .showInNotificationCenter: ["Show in Notification Center"]
        case .playSound: ["Play sound for notifications", "Play sound for notification"]
        case .alertStyle: []
        }
    }

    /// The alert style shown on the page: a selected radio button, or a pop-up button's value.
    static func alertStyle(in window: AXNode) -> AlertStyleControl? {
        let elements = window.descendants(maxDepth: 24, limit: 8000)
        let styles: [AlertStyle: String] = [.none: "None", .banners: "Banners", .alerts: "Alerts"]
        let radios = elements.filter { $0.role == "AXRadioButton" }
        if let selected = radios.first(where: { $0.switchState == .on }),
            let style = styles.first(where: { entry in selected.ownTexts.contains { TextMatch.equals($0, entry.value) } })?.key
        {
            return AlertStyleControl(current: style, choose: { target in
                radios.first { $0.ownTexts.contains { TextMatch.equals($0, styles[target] ?? "") } }?.perform("AXPress") == .success
            })
        }
        let popUp = elements.first { node in
            node.role == "AXPopUpButton" && styles.values.contains { TextMatch.equals(node.textValue ?? "", $0) }
        }
        guard let popUp, let style = styles.first(where: { TextMatch.equals(popUp.textValue ?? "", $0.value) })?.key else {
            return nil
        }
        return AlertStyleControl(current: style, choose: { target in
            guard popUp.perform("AXPress") == .success else {
                return false
            }
            let item = Deadline.after(milliseconds: 2000).poll {
                popUp.descendants(maxDepth: 4, limit: 100).first { $0.role == "AXMenuItem" && TextMatch.equals($0.title ?? "", styles[target] ?? "") }
            }
            return item?.perform("AXPress") == .success
        })
    }

    /// A button that removes the application's notification settings, if the page offers one.
    static func removalButton(in window: AXNode) -> AXNode? {
        window.descendants(maxDepth: 24, limit: 8000).first { node in
            node.role == "AXButton" && node.ownTexts.contains { text in
                ["Remove", "Delete", "Reset", "Remove from List"].contains { TextMatch.equals(text, $0) }
            }
        }
    }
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
    var observation: LoginItemObservation? {
        guard let state = toggle.switchState else {
            return nil
        }
        let image = container.descendants(maxDepth: 4, limit: 200).first { $0.role == "AXImage" }
        return LoginItemObservation(
            matchedName: name, texts: container.allTexts(maxDepth: 4),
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
    /// Selects a style; returns whether the control accepted it.
    let choose: (AlertStyle) -> Bool
}
