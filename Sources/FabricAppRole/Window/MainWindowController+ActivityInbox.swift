internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout
internal import FabricUI

extension MainWindowController {
    var showsActivityFeedOnly: Bool { activityInbox.map { pane.tabContent === $0 } ?? false }

    /// A normal opener restores the current query. The retired command is a compatibility route into Mentions.
    func showActivityView() { selectActivity(mentions: false) }

    func showMentionsView() { selectActivity(mentions: true) }

    private func selectActivity(mentions: Bool) {
        guard let session, session.ui.isLive, lockedSlots.state == .active else { return }
        closeRoomBrowser()
        showMessagesTab()
        activitySourceShown = false
        session.chooseView(.mentions)
        followListScope()
        if mentions { activityInbox?.chooseMentions() }
        activityInbox?.focusRows()
    }

    /// The normal shell keeps the inbox query on the session while its conversation is open or Home is chosen.
    func showActivityFeed(_ shown: Bool) {
        guard shown, let session, lockedSlots.state == .active else {
            leaveActivityInbox()
            return
        }
        let controller = session.activityPage ?? makeActivityInbox(in: session)
        session.activityPage = controller
        activityInbox = controller
        controller.resume()
        if activitySourceShown {
            if pane.tabContent === controller { pane.showTabContent(nil) }
            session.sidebar.showReplacement(controller)
            split.showActivityLayout(detail: true)
            if let window { focus.register(controller.keyboardTarget, as: .roomList, in: window) }
        } else {
            clearInspector()
            session.sidebar.showReplacement(nil)
            split.showActivityLayout(detail: false)
            if pane.tabContent !== controller { pane.showTabContent(controller, keepingWhenStatusChanges: true) }
            conversationCard.showsHeader = false
            if let window { focus.register(controller.keyboardTarget, as: .roomList, in: window) }
        }
        refreshShell()
    }

    func leaveActivityInbox() {
        if let controller = activityInbox {
            if pane.tabContent === controller { pane.showTabContent(nil) }
            if session?.sidebar.replacement === controller { session?.sidebar.showReplacement(nil) }
            controller.pause()
        }
        activitySourceShown = false
        split.hideActivityLayout()
        if let target = session?.list.table, let window { focus.register(target, as: .roomList, in: window) }
    }

    func lockActivityInbox() {
        leaveActivityInbox()
        activityInbox?.lock()
        if let session { lockDetachedActivity(for: session) }
    }

    /// A lock can arrive for an account whose Activity window is open while another account is shown in the main window.
    func lockDetachedActivity(for session: AccountSession) {
        guard case .restricted(.locked, _) = session.health.restriction else { return }
        session.activityPage?.lock()
        if let detached = activityWindows[session.surface.key] {
            (detached.contentViewController as? ActivityInboxController)?.lock()
            detached.window?.orderOut(nil)
        }
    }

    func applyActivityBadge(_ badge: ActivityBadge) {
        guard let tile = shell.rail.mentionsTile else { return }
        if case .count(let count) = badge { tile.tabCount = count } else { tile.tabCount = 0 }
        tile.tabShowsDot = badge == .dot
    }

    /// Back from a source restores the selected feed row. Main-history navigation resumes at the feed root.
    func returnFromActivityDetail() -> Bool {
        guard activitySourceShown, session?.listView.tab == .mentions else { return false }
        activitySourceShown = false
        activityInbox?.detailClosed()
        showActivityFeed(true)
        activityInbox?.focusRows()
        return true
    }

    private func makeActivityInbox(in session: AccountSession) -> ActivityInboxController {
        let controller = ActivityInboxController(session: session)
        styleActivity(controller)
        let account = session.surface.key
        controller.openTarget = { [weak self, weak session] group, home in
            guard let self, let session, session.ui.isLive else { return }
            self.openActivitySource(group, from: session, home: home)
        }
        controller.showSettings = { [weak self] in self?.openSettings(.notifications, account: account) }
        controller.detach = { [weak self, weak session] in
            guard let session, session.ui.isLive else { return }
            self?.openDetachedActivity(for: session)
        }
        return controller
    }

    /// The window and its detached inboxes follow the same text-size setting.
    func refreshActivityStyle() {
        if let activityInbox { styleActivity(activityInbox) }
        for controller in activityWindows.values {
            if let inbox = controller.contentViewController as? ActivityInboxController { styleActivity(inbox) }
        }
    }

    private func styleActivity(_ controller: ActivityInboxController) {
        let scale = CGFloat(textLayout.style.textSize.points) / TranscriptScale.standard.bodyPointSize
        controller.updateStyle(contrast: shell.options.options.contrast, textScale: scale)
    }

    private func openActivitySource(_ group: ActivityGroup, from session: AccountSession, home: Bool) {
        let account = session.surface.key
        if home {
            if self.session === session { session.chooseView(.home) }
            bringForward()
        } else {
            guard self.session === session, lockedSlots.state == .active else { return }
            activitySourceShown = true
            showActivityFeed(true)
        }
        switch group.open {
        case .message(let room, let event, let thread):
            if let thread {
                showEvent(event, in: room, of: account, thread: .thread(root: thread))
            } else {
                show(room, of: account, anchor: .around(event), thread: .main, record: .event(account, room, event)) { [weak self] _ in
                    self?.timeline.flashSearchResult(event, marks: [])
                }
            }
        case .invitation(let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
        }
    }

    private func openDetachedActivity(for session: AccountSession) {
        if case .restricted(.locked, _) = session.health.restriction { return }
        if let existing = activityWindows[session.surface.key] {
            (existing.contentViewController as? ActivityInboxController)?.resume()
            session.ui.reopen(existing)
            return
        }
        let account = session.surface.key
        let feed = makeActivityInbox(in: session)
        feed.openTarget = { [weak self, weak session] group, _ in
            guard let session, session.ui.isLive else { return }
            self?.openActivitySource(group, from: session, home: true)
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: ActivityInboxMetrics.windowSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.activityInboxDetached(account: session.surface.account.userId.rawValue)
        window.minSize = ActivityInboxMetrics.minimumWindowSize
        window.appearance = self.window?.appearance
        window.contentViewController = feed
        window.isReleasedWhenClosed = false
        window.center()
        let closed: @MainActor @Sendable () -> Void = { [weak self, weak feed] in
            feed?.lock()
            self?.activityWindows.removeValue(forKey: account)
        }
        let controller = DetachedActivityWindowController(window: window, closed: closed)
        guard let presentation = session.ui.open(controller, as: .activityInbox, closed: closed) else { return }
        controller.presentation = presentation
        activityWindows[account] = controller
        feed.resume()
    }
}

/// Releases the detached window's feed, portraits and account presentation when it closes.
private final class DetachedActivityWindowController: NSWindowController, NSWindowDelegate {
    /// The account that owns this window's presentation lifetime.
    var presentation: AccountPresentation?
    /// The same cleanup is used when the account leaves and when the user closes the window.
    private let closed: () -> Void

    /// The controller takes ownership of the window delegate for the close notification.
    init(window: NSWindow, closed: @escaping () -> Void) {
        self.closed = closed
        super.init(window: window)
        window.delegate = self
    }

    /// Detached Activity is built in code.
    required init?(coder: NSCoder) { nil }

    /// Ending the scope entry prevents a later account departure from retaining this window.
    func windowWillClose(_ notification: Notification) {
        presentation?.end()
        presentation = nil
        closed()
    }
}
