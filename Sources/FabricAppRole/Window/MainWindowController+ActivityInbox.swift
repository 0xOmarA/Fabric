internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricTextLayout
internal import FabricUI
internal import FabricWork

extension MainWindowController {
    /// The account keeps its page warm on other tabs. Only the visible page handles commands.
    var activityInbox: ActivityInboxController? {
        guard let page = session?.activityPage, page.presented else { return nil }
        return page
    }

    var showsActivityFeedOnly: Bool { activityInbox.map { pane.tabContent === $0 } ?? false }

    /// Open the current view. The retired command is a compatibility route into Mentions.
    func showActivityView() { selectActivity(mentions: false) }

    func showMentionsView() { selectActivity(mentions: true) }

    private func selectActivity(mentions: Bool) {
        guard let session, session.ui.isLive, lockedSlots.state == .active else { return }
        if showsActivityFeedOnly, roomBrowser == nil, search?.isOpen != true {
            if mentions { activityInbox?.chooseMentions() }
            activityInbox?.focusRows()
            return
        }
        let returningFromDetail = activitySourceShown
        if activitySourceShown { activityInbox?.detailClosed() }
        activitySourceReading = nil
        activityReplySource = nil
        closeRoomBrowser()
        visitActivityFeed()
        showMessagesTab()
        activitySourceShown = false
        session.chooseView(.mentions)
        if mentions { activityInbox?.chooseMentions() }
        if returningFromDetail { activityInbox?.focusRows() }
        else { activityInbox?.activityFeed.focusOnEntry() }
    }

    /// Capture the outgoing thread while its card is still attached. The
    /// conversation under a full-width feed is no longer the visible place.
    private func visitActivityFeed() {
        guard let current = history.current else { return }
        history.keepPlace(readingPlaces())
        var feed = HistoryEntry(account: current.account, room: current.room)
        feed.activity = .feed
        history.visit(feed)
        refreshNavigation()
    }

    /// A committed destination leaves Activity, including a result that the
    /// session can draw directly from the local store.
    func leaveActivityForConversation(in session: AccountSession, returningTo tab: RailTab = .home) {
        guard self.session === session, session.listView.tab == .mentions else { return }
        session.chooseView(tab, restoringConversation: false)
        leaveActivityInbox()
    }

    /// Attach a detail only as its conversation arrives. The outgoing transcript
    /// must never appear under the restored notification's selection.
    func restoreActivityLayout(for entry: HistoryEntry) {
        guard let session, session.surface.key == entry.account, session.ui.isLive,
            lockedSlots.state == .active else { return }
        guard let activity = entry.activity else {
            // An inbox thread belongs to its Activity visit, even when the
            // person is returning to the same conversation underneath it.
            if activitySourceShown { closeThread(returningToActivity: false) }
            if session.listView.tab == .mentions {
                // Keep the DM list Activity covered. Going through Home would briefly
                // replace its rows, announce another destination and resize the transcript.
                leaveActivityForConversation(in: session, returningTo: entry.sidebar == .people ? .directMessages : .home)
            } else if entry.sidebar == .people, session.listView.tab != .directMessages {
                session.chooseView(.directMessages, restoringConversation: false)
            } else if entry.sidebar != nil, entry.sidebar != .people, session.listView.tab == .directMessages {
                session.chooseView(.home, restoringConversation: false, wholeAccount: true)
            }
            return
        }
        switch activity {
        case .feed:
            activitySourceShown = false
            activityInbox?.detailClosed()
            session.chooseView(.mentions)
            showActivityFeed(true)
            activityInbox?.focusRows()
            refreshNavigation()
        case .source(let id, let source):
            // The thread we are leaving belongs to the previous room. Closing it
            // after mounting the feed would also close the incoming detail.
            clearInspector(returningToActivity: false)
            split.showRightCard(false)
            activitySourceShown = true
            session.chooseView(.mentions, restoringConversation: false)
            showActivityFeed(true)
            activityInbox?.restoreDetail(id)
            activityReplySource = source
        }
    }

    /// The normal shell keeps the inbox query on the session while its conversation is open or Home is chosen.
    func showActivityFeed(_ shown: Bool) {
        guard shown, let session, lockedSlots.state == .active else {
            guard let activityInbox else { return }
            let wasShown = pane.tabContent === activityInbox
            leaveActivityInbox()
            // The conversation Activity covered gets its header back.
            if wasShown { refreshShell() }
            return
        }
        let controller = activityPage(for: session)
        if controller.presented {
            if activitySourceShown, session.sidebar.replacement === controller { return }
            if !activitySourceShown, pane.tabContent === controller { return }
        }
        controller.resume()
        if activitySourceShown {
            if pane.tabContent === controller {
                if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: controller.view) {
                    window?.makeFirstResponder(nil)
                }
                pane.showTabContent(nil, returnsFocusToComposer: false)
            }
            pane.keepTabAttached(nil)
            session.sidebar.showReplacement(controller)
            split.showActivityLayout(detail: true)
            shell.showActivityHeader(for: controller.activityFeed)
            if let window { focus.register(controller.keyboardTarget, as: .roomList, in: window) }
        } else {
            session.sidebar.showReplacement(nil)
            pane.keepTabAttached(controller)
            if pane.tabContent !== controller { pane.showTabContent(controller, keepingWhenStatusChanges: true) }
            shell.showActivityHeader(for: nil)
            // A glance at the list can cover the conversation and its thread
            // together. Opening a notification still replaces both editors.
            if case .thread = inspector.content, let prior = history.coveredByActivity?.threadPlace,
               prior.reading.timeline == threadCard.composer?.draftKey, !threadCard.awaitsRoot {
                threadCard.composer?.keepDraftNow()
                threadCard.timeline.setAttention(.setAside)
                split.showRightCard(false)
            } else {
                clearInspector()
            }
            split.showActivityLayout(detail: false)
            conversationCard.showsHeader = false
            if let window { focus.register(controller.keyboardTarget, as: .roomList, in: window) }
        }
        refreshShell()
    }

    /// Builds the account's inbox and reads its first page before it is first shown, so Activity's first visit opens on
    /// its rows rather than its loading line.
    func prepareActivityFeed(for session: AccountSession) {
        guard session.ui.isLive, lockedSlots.state == .active else { return }
        activityPage(for: session).prepare()
    }

    private func activityPage(for session: AccountSession) -> ActivityInboxController {
        if let page = session.activityPage {
            // An inactive account can miss changes made in another account's window.
            styleActivity(page)
            return page
        }
        let page = makeActivityInbox(in: session)
        session.activityPage = page
        return page
    }

    /// Attaches the feed after the launch frame, while its content and focus are still hidden.
    func keepPreparedActivityPageAttached() {
        guard let controller = session?.activityPage, lockedSlots.state == .active, !activitySourceShown else { return }
        pane.keepTabAttached(controller)
    }

    func leaveActivityInbox() {
        if activitySourceShown { activityInbox?.detailClosed() }
        activityReplySource = nil
        shell.showActivityHeader(for: nil)
        split.hideActivityLayout(directMessages: session?.listView.tab == .directMessages)
        if let controller = activityInbox {
            if pane.tabContent === controller { pane.showTabContent(nil) }
            if session?.sidebar.replacement === controller { session?.sidebar.showReplacement(nil) }
            controller.hide()
        }
        activitySourceShown = false
        if let target = session?.list.table, let window { focus.register(target, as: .roomList, in: window) }
        if threadCard.timeline.attention == .setAside {
            if let visit = history.current?.threadPlace, visit.reading.timeline == threadCard.composer?.draftKey,
               lockedSlots.state == .active {
                split.showRightCard(true)
                threadCard.timeline.setAttention(.reported)
                if visit.replying { threadCard.focusComposer() }
            } else {
                clearInspector(returningToActivity: false)
            }
        }
    }

    func lockActivityInbox() {
        activitySourceReading = nil
        leaveActivityInbox()
        pane.keepTabAttached(nil)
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

    /// Closing the detail returns to its selected feed row.
    func returnFromActivityDetail() -> Bool {
        guard activitySourceShown, session?.listView.tab == .mentions else { return false }
        activitySourceReading = nil
        activityReplySource = nil
        activitySourceShown = false
        activityInbox?.detailClosed()
        showActivityFeed(true)
        activityInbox?.focusRows()
        visitActivityFeed()
        return true
    }

    private func makeActivityInbox(in session: AccountSession) -> ActivityInboxController {
        let controller = ActivityInboxController(session: session)
        controller.hoverWindow = self
        styleActivity(controller)
        let account = session.surface.key
        controller.openTarget = { [weak self, weak session] group, action in
            guard let self, let session, session.ui.isLive else { return }
            self.openActivitySource(group, from: session, action: action)
        }
        controller.activityFeed.selectReplyText = { [weak self, weak controller] in
            guard let self, let controller, activityInbox === controller, activitySourceShown,
                  let shell = window as? ShellWindow, shell.firstResponder === controller.keyboardTarget,
                  shell.returningComposer == nil, !shell.isUnderSheet else { return false }
            let composer: ComposerController?
            if case .thread = inspector.content {
                composer = threadCard.awaitsRoot ? nil : threadCard.composer
            } else {
                composer = pane.composer
            }
            guard let editor = composer?.textView, editor.isEditable, !editor.isHiddenOrHasHiddenAncestor,
                FormKit.window(of: editor) === shell, shell.makeFirstResponder(editor) else { return false }
            editor.selectAll(nil)
            return true
        }
        controller.openLink = { [weak self, weak session] target, timeline in
            guard let self, let session, session.ui.isLive else { return }
            if case .room = target, self.session === session, session.listView.tab == .mentions {
                session.chooseView(.home, restoringConversation: false)
            }
            self.pane.open(.mention(target), in: timeline)
        }
        controller.closeUnavailableTarget = { [weak self, weak controller] in
            guard let self, self.activityInbox === controller else { return }
            _ = self.returnFromActivityDetail()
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
        if let page = session?.activityPage { styleActivity(page) }
        for controller in activityWindows.values {
            if let inbox = controller.contentViewController as? ActivityInboxController { styleActivity(inbox) }
        }
    }

    private func styleActivity(_ controller: ActivityInboxController) {
        let scale = CGFloat(textLayout.style.textSize.points) / TranscriptScale.standard.bodyPointSize
        controller.updateStyle(contrast: shell.options.options.contrast, textScale: scale)
    }

    private func openActivitySource(_ group: ActivityGroup, from session: AccountSession, action: ActivitySourceAction, detached: Bool = false) {
        let account = session.surface.key
        if action == .home || detached {
            if self.session === session { session.chooseView(.home, restoringConversation: false) }
            bringForward()
        } else {
            guard self.session === session, lockedSlots.state == .active else { return }
            if threadCard.awaitsRoot { closeThread(returningToActivity: false) }
        }
        let navigation = startNavigation()
        let target = action == .detail && !detached ? group.preview.target : group.open
        let opensBesideFeed = action != .home && !detached
        // The full-width feed always starts with the sidebar collapsed. Only
        // the layout after presenting the detail tells us if the rows remain.
        var keepsFeedFocus: Bool { action == .detail && !detached && !split.listItem.isCollapsed }
        switch target {
        case .message(let room, let event, let thread):
            let timeline = thread.map(ThreadSelection.thread) ?? .main
            activitySourceReading = ActivitySourceReading(account: account, event: EventKey(room: room, event: event),
                                                          thread: timeline, members: Set(group.members))
            let replyRoot = thread ?? (action == .reply && !group.isDirect && group.preview.reaction == nil ? event : nil)
            if action != .home {
                activityReplySource = ActivityReplySource(
                    account: account, event: EventKey(room: room, event: event), root: replyRoot,
                    direct: group.isDirect, members: Set(group.members))
            }
            if opensBesideFeed {
                // Read the new detail while the feed still owns the keyboard.
                // Type-ahead belongs only to the requested room and thread.
                let key = TimelineKey(account: account, room: room, thread: replyRoot.map(ThreadSelection.thread) ?? .main)
                if let shell = window as? ShellWindow, !shell.isUnderSheet, !shell.isComposing {
                    let destination = replyRoot == nil ? self.timeline : threadCard.timeline
                    shell.returningComposer = ReturningComposer(
                        navigation: navigation, draft: key, edit: destination.returningEdit(for: key),
                        intent: replyRoot == nil ? .answer : .resume)
                }
                tasks.spawn { [weak self, weak session] in
                    guard let session else { return }
                    let openings: (parent: PreparedTimelineOpening?, replies: PreparedTimelineOpening?)
                    if let replyRoot {
                        let anchor: TimelineAnchor = replyRoot == event ? .liveEnd : .around(event)
                        openings = await Self.threadOpenings(
                            in: session, room: room, root: replyRoot, replies: anchor, needsParent: session.shownRoom != room)
                    } else {
                        openings = (await session.prepareOpening(of: room, at: .around(event)), nil)
                    }
                    guard let self, self.session === session, isLatestNavigation(navigation), isSignedIn(account),
                          lockedSlots.state == .active, session.listView.tab == .mentions, activityInbox?.opened == group.id else {
                        self?.resumeHistoryTyping(navigation, in: nil)
                        return
                    }
                    presentActivityDetail()
                    let keepList = action == .detail && !split.listItem.isCollapsed && !startedWriting(in: navigation)
                    if let replyRoot {
                        showThreadEvent(event, root: replyRoot, in: room, of: account, record: .event(account, room, event),
                                        navigation: navigation, landing: .flash, focusConversation: !keepList, openings: openings)
                    } else {
                        showActivityMessage(event, room: room, account: account, action: action, navigation: navigation,
                                            keepsFeedFocus: keepList, prepared: openings.parent)
                        if keepList, let composer = pane.composer, composer.draftKey == key {
                            composer.prepareForReply()
                        }
                        resumeHistoryTyping(navigation, in: pane.composer)
                    }
                    if keepList { activityInbox?.focusRows() }
                }
            } else if let replyRoot {
                showEvent(event, in: room, of: account, thread: .thread(root: replyRoot), navigation: navigation)
            } else {
                showActivityMessage(event, room: room, account: account, action: action, navigation: navigation, keepsFeedFocus: false)
            }
            acknowledgeActivitySource(in: publisher.facts)
        case .invitation(let room):
            if opensBesideFeed { presentActivityDetail() }
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: navigation,
                 focusConversation: false)
            if !keepsFeedFocus, let button = pane.standingBar?.acceptButton, !button.isHiddenOrHasHiddenAncestor {
                window?.makeFirstResponder(button)
            }
        case .invitationUnavailable:
            break
        }
        if keepsFeedFocus { activityInbox?.focusRows() }
    }

    func startedWriting(in navigation: Int) -> Bool {
        guard let pending = (window as? ShellWindow)?.returningComposer else { return false }
        return pending.navigation == navigation && pending.hasInput
    }

    private func showActivityMessage(
        _ event: EventId, room: RoomId, account: AccountKey, action: ActivitySourceAction, navigation: Int,
        keepsFeedFocus: Bool, prepared: PreparedTimelineOpening? = nil
    ) {
        show(room, of: account, anchor: .around(event), thread: .main, record: .event(account, room, event),
             navigation: navigation, focusConversation: !keepsFeedFocus, interactive: true, prepared: prepared) { [weak self] _ in
            guard let self else { return }
            self.timeline.flashSearchResult(event, marks: [])
            if action == .reply, let field = self.pane.composer?.textView, field.isEditable,
               FormKit.window(of: field) === self.window {
                self.window?.makeFirstResponder(field)
            }
        }
    }

    private func presentActivityDetail() {
        // Retire the previous panel only when its replacement can take over.
        clearInspector(returningToActivity: false)
        split.showRightCard(false)
        if !activitySourceShown {
            activitySourceShown = true
            showActivityFeed(true)
        }
        showMessagesTab()
    }

    func activityOccurrences(from composer: ComposerController, in mode: ComposerMode) -> Set<String> {
        guard let source = activityReplySource, session?.surface.key == source.account, session?.ui.isLive == true,
            lockedSlots.state == .active, composer === pane.composer || composer === threadCard.composer,
            composer.draftKey?.account == source.account, composer.model.room == source.event.room
        else { return [] }
        return source.occurrences(answeredBy: mode)
    }

    /// A successfully presented source reads only the frozen Activity members. The conversation's receipt gate
    /// independently decides which public or private Matrix receipts its normal reading evidence permits.
    func acknowledgeActivitySource(in facts: AttentionFacts) {
        guard let reading = activitySourceReading, let session, session.surface.key == reading.account,
            session.ui.isLive, lockedSlots.state == .active, reading.isPresented(in: facts)
        else { return }
        activitySourceReading = nil
        let commands = session.surface.commands
        session.ui.spawn { [weak self] ui in
            do {
                _ = try await commands.submit(Command(ActivityAttentionCommand(.read, ids: reading.members), lane: .independent, origin: .ui))
            } catch {
                ui.inform(L10n.activityInboxSaveFailed(), on: self?.window)
            }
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
        feed.openTarget = { [weak self, weak session] group, action in
            guard let session, session.ui.isLive else { return }
            self?.openActivitySource(group, from: session, action: action, detached: true)
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: ActivityInboxMetrics.windowSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.activityInboxDetached(account: session.surface.account.userId.rawValue)
        window.contentMinSize = ActivityInboxMetrics.minimumWindowSize
        window.appearance = self.window?.appearance
        window.contentViewController = feed
        window.setContentSize(ActivityInboxMetrics.windowSize)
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

enum ActivitySourceAction {
    case detail, reply, home
}

/// A send can answer the opened occurrence group only in its own conversation or thread.
nonisolated struct ActivityReplySource: Sendable, Hashable {
    let account: AccountKey
    let event: EventKey
    let root: EventId?
    let direct: Bool
    let members: Set<String>

    func occurrences(answeredBy mode: ComposerMode) -> Set<String> {
        switch mode {
        case .new where root == nil && direct: members
        case .thread(let thread) where thread == root || (root == nil && !direct && thread == event.event): members
        case .reply(_, .thread(let thread)) where thread == root || (root == nil && !direct && thread == event.event): members
        case .reply(let target, .main) where root == nil && target == event.event: members
        default: []
        }
    }
}

/// A frozen activation awaits its exact account, room, thread and event in the visibly presented timeline.
nonisolated struct ActivitySourceReading: Sendable {
    let account: AccountKey
    let event: EventKey
    let thread: ThreadSelection
    let members: Set<String>

    func isPresented(in facts: AttentionFacts) -> Bool {
        guard case .app(let app) = facts, app.window == .keyAndVisible, app.session == .active else { return false }
        var shown = app.alsoShown
        if case .showing(let conversation) = app.timeline { shown.append(conversation) }
        return shown.contains { visible in
            visible.account == account && visible.room == event.room && visible.thread == thread
                && visible.rows.contains { $0.event == event }
        }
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
