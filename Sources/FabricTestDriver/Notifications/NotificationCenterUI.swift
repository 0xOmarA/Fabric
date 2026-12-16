internal import AppKit
internal import FabricTestChannel

/// Banners, alerts and the Notification Center history, driven through the Accessibility tree of the
/// `NotificationCenter` process (`com.apple.notificationcenterui`), which draws them all, including the notification
/// permission prompt.
///
/// Notifications are found by text, never by position: the probe puts the notification identifier in each body, so one
/// fragment names exactly one notification. A notification element is one whose subrole starts with
/// `AXNotificationCenter` (banner, alert, stack) or a group that offers custom actions; the deepest matching element is
/// used, because the outer groups of a stack match too. Actions are looked for in three places, in this order: the
/// element's custom actions (`Name:Reply`), buttons inside it, and the items of its Options menu. Banners and the
/// Notification Center history are drawn in windows of the same process, so every lookup names the surface it searches
/// (`NotificationSurface`): a banner is never looked for in a history window, nor a history entry in a banner.
enum NotificationCenterUI {
    /// The bundle identifier of the process that draws notifications.
    static let bundleIdentifier = "com.apple.notificationcenterui"

    /// Finds the notification, first on banners and then, if the scope allows, in the opened Notification Center (which
    /// `body` may use while it is open and which is closed afterwards). Returns the body's answer, or `notFound` when
    /// no notification matched before the deadline. While the run asks for the built-in display (`SystemWindowGate`),
    /// the history is not opened: a notification no banner shows answers the gate's refusal.
    static func withNotification(
        _ match: NotificationMatch, scope: NotificationScope, deadline: Deadline,
        _ body: (FoundNotification) -> DriverResult
    ) -> DriverResult {
        let bannerDeadline = switch scope {
        case .banner: deadline
        case .bannerOrNotificationCenter: deadline.capped(atMilliseconds: 4000)
        }
        if let banner = bannerDeadline.poll({ find(match, on: .banners, within: bannerDeadline) }) {
            return body(banner)
        }
        switch scope {
        case .banner:
            return .notFound(what: "a banner showing \"\(match.text)\" of \(match.appName)")
        case .bannerOrNotificationCenter:
            let opening = NotificationCenterHistory.open(deadline: deadline)
            guard case .opened(let history) = opening else {
                if case .refused(let refusal) = opening {
                    return refusal
                }
                return .failed(reason: "Notification Center could not be opened through the menu-bar clock")
            }
            defer { history.close() }
            let historyDeadline = deadline.capped(atMilliseconds: 2000)
            let found = historyDeadline.poll { find(match, on: .history(history), within: historyDeadline) }
                ?? expandingStacks(of: match, in: history, deadline: deadline)
            guard let found else {
                return .notFound(what: "a notification showing \"\(match.text)\" of \(match.appName)")
            }
            return body(found)
        }
    }

    /// Whether a banner matching `match` is on screen now.
    static func bannerShown(_ match: NotificationMatch, within deadline: Deadline) -> Bool {
        find(match, on: .banners, within: deadline) != nil
    }

    /// The deepest notification element of `surface` showing `match.text`, preferring one that also shows the
    /// application; every candidate is read only while `deadline` has not passed.
    static func find(
        _ match: NotificationMatch, on surface: NotificationSurface, within deadline: Deadline
    ) -> FoundNotification? {
        let candidates = Array(
            notificationElements(on: surface, within: deadline).until(deadline).filter {
                $0.shows(match.text, within: deadline)
            })
        let preferred = Array(candidates.until(deadline).filter { $0.shows(match.appName, within: deadline) })
        return (preferred.last ?? candidates.last).map { FoundNotification(node: $0, place: surface.place) }
    }

    /// Every notification-like element in the windows of `surface`, chosen while the walk reads them.
    static func notificationElements(on surface: NotificationSurface, within deadline: Deadline) -> [AXNode] {
        let elements = surface.windows().lazy.flatMap { $0.descendants(maxDepth: 12, limit: 1500, within: deadline) }
        return Array(
            elements.filter { node in
                (node.subrole?.hasPrefix("AXNotificationCenter") ?? false)
                    || (node.role == "AXGroup" && node.actionNames.contains { $0.hasPrefix("Name:") })
            })
    }

    /// The windows of the notification process that can show banners: none while the history is shown, because the
    /// history lists delivered notifications that are no banner in the same window.
    static func bannerWindows() -> [AXNode] {
        let deadline = Deadline.after(milliseconds: 1000)
        return NotificationCenterHistory.isOpen(within: deadline) ? [] : NotificationCenterHistory.processWindows()
    }

    /// Presses the stacks of the open history that show the application once, so a stacked notification becomes its own
    /// element, and looks for it again until the deadline. Pressing only once matters: a second press collapses the
    /// stack.
    private static func expandingStacks(
        of match: NotificationMatch, in history: NotificationCenterHistory, deadline: Deadline
    ) -> FoundNotification? {
        notificationElements(on: .history(history), within: deadline).until(deadline)
            .filter { ($0.subrole?.contains("Stack") ?? false) && $0.shows(match.appName, within: deadline) }
            .forEach { _ = $0.perform("AXPress") }
        return deadline.poll { find(match, on: .history(history), within: deadline) }
    }

    /// Clicks the notification: its default action.
    static func click(_ notification: FoundNotification) -> PressOutcome {
        guard notification.node.actionNames.contains("AXPress") else {
            return .unavailable(offered: notification.node.actions.map(\.title))
        }
        return notification.node.press("AXPress", describedAs: "AXPress")
    }

    /// Presses the action labelled `label`: a custom action, a button inside the notification, or an item of its
    /// Options menu.
    static func press(_ label: String, on notification: FoundNotification, deadline: Deadline) -> PressOutcome {
        let node = notification.node
        if let action = node.actions.first(where: { TextMatch.equals($0.title, label) }) {
            return node.press(action.raw, describedAs: action.title)
        }
        if let button = node.descendants(maxDepth: 6, limit: 300, within: deadline).first(where: { isButton($0, labelled: label) }) {
            return button.press("AXPress", describedAs: "button \(label)")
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
            menuElements(within: menuDeadline).first { node in
                node.role == "AXMenuItem" && TextMatch.equals(node.title ?? "", label)
            }
        }
        guard let item else {
            let offered = menuElements(within: deadline).compactMap { $0.role == "AXMenuItem" ? $0.title : nil }
            return .unavailable(offered: offered)
        }
        return item.press("AXPress", describedAs: "Options > \(label)")
    }

    /// Every element below the notification process and its windows, where an open menu's items are, as one lazy walk
    /// that a search runs over directly.
    private static func menuElements(within deadline: Deadline) -> some Sequence<AXNode> {
        let roots = AXNode.application(bundleIdentifier: bundleIdentifier).map { [$0] + $0.windows } ?? []
        return roots.lazy.flatMap { $0.descendants(maxDepth: 8, limit: 800, within: deadline) }
    }

    /// Presses Reply, types `text` into the field that appears and sends it with the field's own controls: the Send
    /// button, else the field's confirm action. A field that offers neither is reported, never sent with a key: a key
    /// the driver posted would go to whichever app has the person's focus.
    ///
    /// On macOS 27 the banner's Reply action answers an Accessibility error although it opens the reply field, so the
    /// press counts as refused only when no field appears afterwards.
    static func reply(_ text: String, on notification: FoundNotification, deadline: Deadline) -> PressOutcome {
        let opened = press("Reply", on: notification, deadline: deadline)
        let pressed: String
        switch opened {
        case .unavailable:
            return opened
        case .pressed(let what), .refused(let what):
            pressed = what
        }
        let fieldDeadline = deadline.capped(atMilliseconds: 4000)
        let field = fieldDeadline.poll { textField(near: notification.node, within: fieldDeadline) }
        guard let field else {
            return switch opened {
            case .refused: opened
            case .pressed, .unavailable: .unavailable(offered: ["no reply field appeared"])
            }
        }
        _ = field.setFlag("AXFocused", true)
        guard field.set("AXValue", text: text) == .success else {
            return .refused("typing into the reply field")
        }
        if let send = sendButton(near: field, within: deadline), send.perform("AXPress") == .success {
            return .pressed("\(pressed), Send")
        }
        if field.actionNames.contains("AXConfirm"), field.perform("AXConfirm") == .success {
            return .pressed("\(pressed), AXConfirm")
        }
        return .unavailable(offered: ["no Send button and no AXConfirm on the reply field, which offers \(field.actionNames)"])
    }

    /// The reply field: inside the notification if it is there, else anywhere in the notification process.
    private static func textField(near node: AXNode, within deadline: Deadline) -> AXNode? {
        let isField: (AXNode) -> Bool = { ["AXTextField", "AXTextArea"].contains($0.role ?? "") }
        if let inside = node.descendants(maxDepth: 8, limit: 400, within: deadline).first(where: isField) {
            return inside
        }
        return AXNode.application(bundleIdentifier: bundleIdentifier)?.windows.lazy
            .flatMap { $0.descendants(maxDepth: 12, limit: 1500, within: deadline) }.first(where: isField)
    }

    /// The Send button of a reply field, looked for around it: among the descendants of the field's parent, then of its
    /// grandparent.
    private static func sendButton(near field: AXNode, within deadline: Deadline) -> AXNode? {
        sequence(first: field) { $0.parent }.until(deadline).dropFirst().prefix(2)
            .flatMap { $0.descendants(maxDepth: 4, limit: 200, within: deadline) }
            .first { isButton($0, labelled: "Send") }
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
            Array(
                notificationElements(on: .banners, within: deadline).until(deadline).filter { candidate in
                    candidate.shows(appName, within: deadline) && offers(label, candidate, within: deadline)
                }
            ).last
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

/// Pressing with the outcome a notification command reports.
extension AXNode {
    /// Performs `action` and reports it as `description`, with the Accessibility error when it was refused.
    func press(_ action: String, describedAs description: String) -> PressOutcome {
        let error = perform(action)
        return error == .success ? .pressed(description) : .refused("\(description) (AXError \(error.rawValue))")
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

/// Where notifications are looked for: which windows of the notification process a lookup searches.
enum NotificationSurface {
    /// The windows that can show banners and alerts, every history window excluded.
    case banners
    /// The windows of a history the driver opened.
    case history(NotificationCenterHistory)

    /// Where a notification found here is reported to be.
    var place: NotificationPlace {
        switch self {
        case .banners: .banner
        case .history: .notificationCenter
        }
    }

    /// The windows to search, read now.
    func windows() -> [AXNode] {
        switch self {
        case .banners: NotificationCenterUI.bannerWindows()
        case .history(let history): history.windows
        }
    }
}

/// The Notification Center history, opened by pressing the clock in the menu bar (an extra of the `ControlCenter`
/// process, found by `MenuExtras`) and closed by pressing it again, but only while it is still open: a press on a
/// closed history would open it, and nothing would close it.
///
/// On macOS 27 banners and the history are drawn in the same `Notification Center` window: the history is that window
/// while it shows its widgets and their "Edit Widgets" button, which no banner shows. So the history is known by that
/// landmark (`isOpen`), banner lookups find nothing while it is shown (a history that stayed open, after a close that
/// failed or a press macOS ignored, never passes for a banner), and history lookups search the window only while it is
/// shown.
struct NotificationCenterHistory {
    /// The clock item that opened it.
    private let clock: AXNode

    /// The windows of the notification process, which show the history while it is open.
    var windows: [AXNode] {
        Self.isOpen(within: .after(milliseconds: 1000)) ? Self.processWindows() : []
    }

    /// Opens Notification Center and waits up to 1.5 s for its history; `unavailable` when the clock cannot be found or
    /// pressed, the command's deadline has passed, or the history did not appear. The wait has its own bound rather
    /// than the command's deadline, so a history opened just before the deadline is still seen, and so closed. While the
    /// run asks for the built-in display (`SystemWindowGate`), it presses nothing and answers the gate's refusal: the
    /// history is a menu-bar extra's panel, which takes the keyboard while it is open and shows where macOS puts it, on
    /// the main display.
    static func open(deadline: Deadline) -> HistoryOpening {
        if let refusal = SystemWindowGate.process.refusal(opening: "the Notification Center history") {
            return .refused(refusal)
        }
        guard !deadline.hasPassed, let clock = MenuExtras.item("com.apple.menuextra.clock", within: deadline) else {
            return .unavailable
        }
        let history = NotificationCenterHistory(clock: clock)
        guard !isOpen(within: deadline) else {
            return .opened(history)
        }
        guard clock.perform("AXPress") == .success else {
            return .unavailable
        }
        let wait = Deadline.after(milliseconds: 1500)
        guard wait.poll({ isOpen(within: wait) ? true : nil }) != nil else {
            return .unavailable
        }
        return .opened(history)
    }

    /// Whether the history is shown now: a window of the notification process holds the widgets' "Edit Widgets"
    /// button or the widget grid.
    static func isOpen(within deadline: Deadline) -> Bool {
        processWindows().until(deadline).contains { window in
            window.descendants(maxDepth: 6, limit: 400, within: deadline).contains { node in
                node.identifier == "widget-editor-button" || node.role == "AXOpaqueProviderGroup"
            }
        }
    }

    /// The windows of the notification process, read now.
    static func processWindows() -> [AXNode] {
        AXNode.application(bundleIdentifier: NotificationCenterUI.bundleIdentifier)?.windows ?? []
    }

    /// Closes Notification Center: presses the clock only while the history is still shown, then waits up to 1.5 s
    /// for it to go (its own bound, so the history is closed even after the command's deadline).
    func close() {
        guard Self.isOpen(within: .after(milliseconds: 1000)) else {
            return
        }
        _ = clock.perform("AXPress")
        let wait = Deadline.after(milliseconds: 1500)
        _ = wait.poll { Self.isOpen(within: wait) ? nil : true }
    }
}

/// What opening the Notification Center history came to.
enum HistoryOpening {
    /// It is open.
    case opened(NotificationCenterHistory)
    /// The run asks for the built-in display (`SystemWindowGate`); the gate's answer.
    case refused(DriverResult)
    /// It could not be opened.
    case unavailable
}
