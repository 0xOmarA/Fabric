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

    /// The row of the first of `names` that has a switch, waiting for the pane to load it.
    static func row(named names: [String], in window: AXNode, deadline: Deadline) -> SettingsRow? {
        deadline.poll {
            let elements = Array(window.descendants(maxDepth: 24, limit: 8000, within: deadline))
            return names.lazy.compactMap { row(named: $0, among: elements, within: deadline) }.first
        }
    }

    /// The row of `name` among `elements`.
    private static func row(named name: String, among elements: [AXNode], within deadline: Deadline) -> SettingsRow? {
        if let labelled = elements.first(where: { isSwitch($0) && $0.ownTexts.contains { TextMatch.equals($0, name) } }) {
            return SettingsRow(name: name, container: labelled.parent ?? labelled, toggle: labelled)
        }
        let labels = elements.filter { $0.role == "AXStaticText" && $0.ownTexts.contains { TextMatch.equals($0, name) } }
        return labels.lazy.compactMap { label in
            sequence(first: label) { $0.parent }.dropFirst().prefix(4).lazy.compactMap { ancestor in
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
        let elements = Array(window.descendants(maxDepth: 24, limit: 8000, within: deadline))
        let named = elements.filter { node in node.ownTexts.contains { TextMatch.equals($0, app.name) } }
        let entry = named.first { $0.role != "AXStaticText" } ?? named.first.flatMap(\.parent)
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

    /// The alert style shown on the page: a selected radio button, or a pop-up button's value.
    static func alertStyle(in window: AXNode, within deadline: Deadline) -> AlertStyleControl? {
        let elements = Array(window.descendants(maxDepth: 24, limit: 8000, within: deadline))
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
            let menuDeadline = Deadline.after(milliseconds: 2000)
            let item = menuDeadline.poll {
                popUp.descendants(maxDepth: 4, limit: 100, within: menuDeadline).first {
                    $0.role == "AXMenuItem" && TextMatch.equals($0.title ?? "", styles[target] ?? "")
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
    /// Selects a style; returns whether the control accepted it.
    let choose: (AlertStyle) -> Bool
}
