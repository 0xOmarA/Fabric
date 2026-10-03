internal import AppKit
internal import CoreGraphics

/// Banners, alerts and the Notification Center history, driven through the Accessibility tree of the
/// `NotificationCenter` process (`com.apple.notificationcenterui`), which draws them all, including the notification
/// permission prompt.
///
/// Notifications are found by text, never by position: the probe puts the notification identifier in each body, so one
/// fragment names exactly one notification. A notification element is one whose subrole starts with
/// `AXNotificationCenter` (banner, alert, stack) or a group that offers custom actions; the deepest matching element is
/// used, because the outer groups of a stack match too. Actions are looked for in three places, in this order: the
/// element's custom actions (`Name:Reply`), buttons inside it, and the items of its Options menu.
enum NotificationCenterUI {
    /// The bundle identifier of the process that draws notifications.
    static let bundleIdentifier = "com.apple.notificationcenterui"

    /// Finds the notification, first on banners and then, if the scope allows, in the opened Notification Center (which
    /// `body` may use while it is open and which is closed afterwards). Returns the body's answer, or `notFound` when
    /// no notification matched before the deadline.
    static func withNotification(
        _ match: NotificationMatch, scope: NotificationScope, deadline: Deadline,
        _ body: (FoundNotification) -> DriverResult
    ) -> DriverResult {
        let bannerDeadline = switch scope {
        case .banner: deadline
        case .bannerOrNotificationCenter: deadline.capped(atMilliseconds: 4000)
        }
        if let banner = bannerDeadline.poll({ find(match, place: .banner, within: bannerDeadline) }) {
            return body(banner)
        }
        switch scope {
        case .banner:
            return .notFound(what: "a banner showing \"\(match.text)\" of \(match.appName)")
        case .bannerOrNotificationCenter:
            guard let history = NotificationCenterHistory.open(deadline: deadline) else {
                return .failed(reason: "Notification Center could not be opened through the menu-bar clock")
            }
            defer { history.close() }
            let historyDeadline = deadline.capped(atMilliseconds: 2000)
            let found = historyDeadline.poll { find(match, place: .notificationCenter, within: historyDeadline) }
                ?? expandingStacks(of: match, deadline: deadline)
            guard let found else {
                return .notFound(what: "a notification showing \"\(match.text)\" of \(match.appName)")
            }
            return body(found)
        }
    }

    /// Whether a banner matching `match` is on screen now.
    static func bannerShown(_ match: NotificationMatch, within deadline: Deadline) -> Bool {
        find(match, place: .banner, within: deadline) != nil
    }

    /// The deepest notification element showing `match.text`, preferring one that also shows the application.
    static func find(_ match: NotificationMatch, place: NotificationPlace, within deadline: Deadline) -> FoundNotification? {
        let candidates = notificationElements(within: deadline).filter { $0.shows(match.text, within: deadline) }
        let preferred = candidates.filter { $0.shows(match.appName, within: deadline) }
        return (preferred.last ?? candidates.last).map { FoundNotification(node: $0, place: place) }
    }

    /// Every notification-like element in the windows of the notification process.
    static func notificationElements(within deadline: Deadline) -> [AXNode] {
        guard let process = AXNode.application(bundleIdentifier: bundleIdentifier) else {
            return []
        }
        return process.windows.flatMap { $0.descendants(maxDepth: 12, limit: 1500, within: deadline) }.filter { node in
            (node.subrole?.hasPrefix("AXNotificationCenter") ?? false)
                || (node.role == "AXGroup" && node.actionNames.contains { $0.hasPrefix("Name:") })
        }
    }

    /// Presses the stacks that show the application once, so a stacked notification becomes its own element, and looks
    /// for it again until the deadline. Pressing only once matters: a second press collapses the stack.
    private static func expandingStacks(of match: NotificationMatch, deadline: Deadline) -> FoundNotification? {
        notificationElements(within: deadline)
            .filter { ($0.subrole?.contains("Stack") ?? false) && $0.shows(match.appName, within: deadline) }
            .forEach { _ = $0.perform("AXPress") }
        return deadline.poll { find(match, place: .notificationCenter, within: deadline) }
    }

    /// Clicks the notification: its default action.
    static func click(_ notification: FoundNotification) -> PressOutcome {
        guard notification.node.actionNames.contains("AXPress") else {
            return .unavailable(offered: notification.node.actions.map(\.title))
        }
        return notification.node.perform("AXPress") == .success ? .pressed("AXPress") : .refused("AXPress")
    }

    /// Presses the action labelled `label`: a custom action, a button inside the notification, or an item of its
    /// Options menu.
    static func press(_ label: String, on notification: FoundNotification, deadline: Deadline) -> PressOutcome {
        let node = notification.node
        if let action = node.actions.first(where: { TextMatch.equals($0.title, label) }) {
            return node.perform(action.raw) == .success ? .pressed(action.title) : .refused(action.title)
        }
        if let button = node.descendants(maxDepth: 6, limit: 300, within: deadline).first(where: { isButton($0, labelled: label) }) {
            return button.perform("AXPress") == .success ? .pressed("button \(label)") : .refused("button \(label)")
        }
        return pressThroughOptions(label, on: node, deadline: deadline)
    }

    /// Opens the Options menu (a custom action or a button) and presses its item `label`.
    private static func pressThroughOptions(_ label: String, on node: AXNode, deadline: Deadline) -> PressOutcome {
        let customAction = node.actions.first { TextMatch.equals($0.title, "Options") }.map { action in
            { node.perform(action.raw) }
        }
        let button = node.descendants(maxDepth: 6, limit: 300, within: deadline).first { isButton($0, labelled: "Options") }.map { button in
            { button.perform("AXPress") }
        }
        guard let open = customAction ?? button, open() == .success else {
            return .unavailable(offered: node.actions.map(\.title))
        }
        let menuDeadline = deadline.capped(atMilliseconds: 3000)
        let item = menuDeadline.poll {
            menuItems(within: menuDeadline).first { TextMatch.equals($0.title ?? "", label) }
        }
        guard let item else {
            return .unavailable(offered: menuItems(within: deadline).compactMap(\.title))
        }
        return item.perform("AXPress") == .success ? .pressed("Options > \(label)") : .refused("Options > \(label)")
    }

    /// The menu items currently shown by the notification process.
    private static func menuItems(within deadline: Deadline) -> [AXNode] {
        guard let process = AXNode.application(bundleIdentifier: bundleIdentifier) else {
            return []
        }
        return ([process] + process.windows).flatMap { $0.descendants(maxDepth: 8, limit: 800, within: deadline) }
            .filter { $0.role == "AXMenuItem" }
    }

    /// Presses Reply, types `text` into the field that appears and sends it (the Send button, else the field's confirm
    /// action, else the Return key).
    static func reply(_ text: String, on notification: FoundNotification, deadline: Deadline) -> PressOutcome {
        let opened = press("Reply", on: notification, deadline: deadline)
        guard case .pressed = opened else {
            return opened
        }
        let fieldDeadline = deadline.capped(atMilliseconds: 4000)
        let field = fieldDeadline.poll { textField(near: notification.node, within: fieldDeadline) }
        guard let field else {
            return .unavailable(offered: ["no reply field appeared"])
        }
        _ = field.setFlag("AXFocused", true)
        guard field.set("AXValue", text: text) == .success else {
            return .refused("typing into the reply field")
        }
        if let send = replyFieldNeighbours(field, within: deadline).first(where: { isButton($0, labelled: "Send") }),
            send.perform("AXPress") == .success
        {
            return .pressed("Reply, Send")
        }
        if field.actionNames.contains("AXConfirm"), field.perform("AXConfirm") == .success {
            return .pressed("Reply, AXConfirm")
        }
        KeyboardEvents.pressReturn()
        return .pressed("Reply, Return key")
    }

    /// The reply field: inside the notification if it is there, else anywhere in the notification process.
    private static func textField(near node: AXNode, within deadline: Deadline) -> AXNode? {
        let isField: (AXNode) -> Bool = { ["AXTextField", "AXTextArea"].contains($0.role ?? "") }
        if let inside = node.descendants(maxDepth: 8, limit: 400, within: deadline).first(where: isField) {
            return inside
        }
        return AXNode.application(bundleIdentifier: bundleIdentifier)?.windows
            .flatMap { $0.descendants(maxDepth: 12, limit: 1500, within: deadline) }.first(where: isField)
    }

    /// The elements around a reply field where its Send button is: the field's parent's and grandparent's descendants.
    private static func replyFieldNeighbours(_ field: AXNode, within deadline: Deadline) -> [AXNode] {
        [field.parent, field.parent?.parent].compactMap { $0 }.flatMap {
            $0.descendants(maxDepth: 4, limit: 200, within: deadline)
        }
    }

    /// Whether `node` is a button labelled `label`.
    static func isButton(_ node: AXNode, labelled label: String) -> Bool {
        node.role == "AXButton" && node.ownTexts.contains { TextMatch.equals($0, label) }
    }

    /// Waits for the permission prompt of `appName` and presses `answer` on it.
    static func answerPermissionPrompt(appName: String, answer: PermissionAnswer, deadline: Deadline) -> DriverResult {
        let label = switch answer {
        case .allow: "Allow"
        case .dontAllow: "Don't Allow"
        }
        let prompt = deadline.poll {
            notificationElements(within: deadline).last { candidate in
                candidate.shows(appName, within: deadline) && offers(label, candidate, within: deadline)
            }
        }
        guard let prompt else {
            return .notFound(what: "the notification permission prompt of \(appName)")
        }
        let texts = prompt.allTexts(within: deadline)
        return switch press(label, on: FoundNotification(node: prompt, place: .banner), deadline: deadline) {
        case .pressed: .promptAnswered(outcome: PromptOutcome(answer: answer, texts: texts))
        case .refused(let what): .failed(reason: "pressing \(what) on the permission prompt was refused")
        case .unavailable(let offered): .failed(reason: "the permission prompt offered \(offered), not \(label)")
        }
    }

    /// Whether `node` offers `label` directly or behind its Options menu.
    private static func offers(_ label: String, _ node: AXNode, within deadline: Deadline) -> Bool {
        let titles = node.actions.map(\.title)
        return titles.contains { TextMatch.equals($0, label) || TextMatch.equals($0, "Options") }
            || node.descendants(maxDepth: 6, limit: 300, within: deadline).contains {
                isButton($0, labelled: label) || isButton($0, labelled: "Options")
            }
    }
}

/// A notification element and where it was found.
struct FoundNotification {
    /// The element.
    let node: AXNode
    /// Banner or Notification Center.
    let place: NotificationPlace

    /// What `findNotification` reports about it, read before `deadline`.
    func sighting(within deadline: Deadline) -> NotificationSighting {
        NotificationSighting(place: place, texts: node.allTexts(within: deadline), actions: node.actions.map(\.title))
    }
}

/// The outcome of pressing something on a notification.
enum PressOutcome: Equatable {
    /// Pressed; the description names what.
    case pressed(String)
    /// The element refused the action.
    case refused(String)
    /// Nothing with that label was offered; the labels that were are kept.
    case unavailable(offered: [String])

    /// The driver result of a press that did not happen.
    var failure: DriverResult? {
        switch self {
        case .pressed: nil
        case .refused(let what): .failed(reason: "\(what) was refused")
        case .unavailable(let offered): .notFound(what: "the action among \(offered)")
        }
    }
}

/// The Notification Center history, opened by pressing the clock in the menu bar (an extra of the `ControlCenter`
/// process) and closed by pressing it again.
struct NotificationCenterHistory {
    /// The clock item that opened it.
    private let clock: AXNode

    /// Opens Notification Center and waits for its window.
    static func open(deadline: Deadline) -> NotificationCenterHistory? {
        guard let controlCenter = AXNode.application(bundleIdentifier: "com.apple.controlcenter") else {
            return nil
        }
        let extras = controlCenter.node("AXExtrasMenuBar")?.children ?? []
        let windowsBefore = windowCount()
        guard let clock = extras.first(where: { ($0.identifier ?? "").contains("clock") }),
            clock.perform("AXPress") == .success
        else {
            return nil
        }
        _ = deadline.capped(atMilliseconds: 1500).poll { windowCount() > windowsBefore ? true : nil }
        return NotificationCenterHistory(clock: clock)
    }

    /// How many windows the notification process has (banners and the history each add one).
    private static func windowCount() -> Int {
        AXNode.application(bundleIdentifier: NotificationCenterUI.bundleIdentifier)?.windows.count ?? 0
    }

    /// Closes Notification Center.
    func close() {
        _ = clock.perform("AXPress")
        Deadline.spin(for: .milliseconds(300))
    }
}

/// Key presses posted as system events, the last resort when an interface offers no Accessibility action.
enum KeyboardEvents {
    /// Presses and releases Return.
    static func pressReturn() {
        press(virtualKey: 36)
    }

    /// Presses and releases Escape.
    static func pressEscape() {
        press(virtualKey: 53)
    }

    /// Posts a key down and a key up for `virtualKey` to the HID event tap (needs the Accessibility grant).
    private static func press(virtualKey: CGKeyCode) {
        [true, false].forEach { down in
            CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }
}
