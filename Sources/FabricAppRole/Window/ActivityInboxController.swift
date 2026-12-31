internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricPlatform
internal import FabricPresentation
internal import FabricRichText
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork

/// One window's inbox query and selection. The reader and local commands are bound to the session's account.
final class ActivityInboxController: ProgrammaticViewController {
    private weak var session: AccountSession?
    private let inbox: ActivityInbox
    private let feed = ActivityFeedPane(labels: .localized, header: ActivityInboxController.pageHeader()) { $0.attachPointer() }
    private let timeSource: TimeSource
    private let tasks: ModelTasks
    private(set) var selected = "all"
    /// A menu command can arrive before the user's visible presets have loaded.
    private var requestedPreset: ActivityReasons?
    private var query = ActivityQuery()
    private var search = ""
    private var density = ActivityFeedDensity.detailed
    private var revision = 0
    private var reading: ModelTask?
    private var following: ModelTask?
    private(set) var presented = false
    private var refreshOnPresentation = false
    /// Coalesces changes to a retained text search until the user returns or the burst ends.
    private var hiddenSearchRefresh: ModelTask?
    private var renderOnPresentation = false
    /// A commit arrived while a page read was still in flight.
    private var refreshAfterRead = false
    private var page: ActivityPage?
    private var importingHistory = false
    private var olderMentions = OlderMentions.notAsked
    private var olderAwaitingRows: OlderMentionsBatch?
    private var readingOlder: ModelTask?
    private var groups: [ActivityGroup] = []
    private var arrivalHold: ModelTask?
    private var searchFeedback: ModelTask?
    /// Only mask captured members until the next store snapshot. New replies retain their own unread state.
    private var pendingReads: [String: UUID] = [:]
    private var checked: [String: Set<String>] = [:]
    /// Whether the current selection has been expanded to the full query.
    private var selectionExpanded = false
    /// Rejects a pending bulk read after selection changes, even when the new predicate looks identical.
    private var selectionRevision = 0
    private(set) var opened: String?
    /// Keep the rows read in this detail view stable until the person
    /// leaves the detail. Badges and receipts still update immediately.
    private var readingBesideFeed: Set<String> = []
    private var failedPageRequest: Bool?
    private var readFailed: Bool { failedPageRequest != nil }
    private var actionFailure: (message: String, retry: () -> Void)?
    private var unreadInFrozenSelection: Set<String> = []
    private var pendingNextUnreadOnly: Bool?
    /// Keeps the previous snapshot visible while a new filter read is pending.
    private var replacingFilterResults = false
    private var loadingMore = false
    private var popover: CardPopover?
    private var rowMenu: MenuCard?
    private var rowMenuGroup: ActivityGroup?
    private var rowMenuRead: ModelTask?
    private var activationAnchor: String?
    /// Saved definitions are refreshed from the account store. Search and selection stay with this window.
    private var views: [String: ActivitySavedView] = [:]
    private var savedOrder: [String] = []
    /// Tab counts outlive the current query, including the time spent waiting for its replacement.
    private var badges: ActivityBadgeSnapshot?
    private var portraitRequests: [MxcUri: () -> Void] = [:]
    private var portraits: [MxcUri: NSImage] = [:]
    private var fallbackPortraits: [UserId: NSImage] = [:]
    private lazy var unknownPortrait = AvatarContent.personNotKnown.image(side: 36)
    private var contrast: ContrastSetting?

    var openTarget: (ActivityGroup, ActivitySourceAction) -> Void = { _, _ in }
    var openLink: (MentionTarget, TimelineKey) -> Void = { _, _ in }
    /// Detached Activity panels use the same account window for navigation and preview data.
    weak var hoverWindow: MainWindowController?
    var previewSession: AccountSession? { presented ? session : nil }
    /// Returns the feed to full width when its open invitation no longer exposes a source.
    var closeUnavailableTarget: () -> Void = {}
    var showSettings: () -> Void = {}
    var detach: () -> Void = {}
    var keyboardTarget: NSView { feed.keyboardTarget }
    var activityFeed: ActivityFeedPane { feed }

    init(session: AccountSession) {
        self.session = session
        timeSource = session.surface.time
        tasks = ModelTasks(taskActivity: session.surface.feed.taskActivity)
        inbox = ActivityInbox(account: session.surface.key, user: session.surface.account.userId,
                              plaintext: DecryptedPayloadReader(), vocabulary: AppProcess.vocabulary)
        super.init()
        feed.onAction = { [weak self] action in self?.perform(action) }
        feed.onDismissActions = { bar in
            if let target = Tooltips.shared.target, target === bar || target.isDescendant(of: bar) {
                Tooltips.shared.dismiss()
            }
        }
        feed.onLeaveActions = { [weak self] in self?.releaseArrivals() }
        let clock = OpenedClock.continuous(of: timeSource)
        feed.pointerAfterScrolling = { [weak self] in
            try await clock.sleep(for: TimelineViewController.scrollerRest)
            guard let self, presented, rowMenu == nil, popover == nil, let window = FormKit.window(of: feed),
                window.isVisible, let content = window.contentView else { return nil }
            let point = SuiteTrackingLocation.point(in: window) ?? window.mouseLocationOutsideOfEventStream
            return content.hitTest(point)?.isDescendant(of: feed) == true ? point : nil
        }
        feed.onLinkHover = { [weak self] id, link, view in
            guard let link, let (target, timeline) = self?.link(link, in: id) else {
                TimelineHoverPreview.shared.leave(view)
                return
            }
            let leading = if case .user = target { true } else { false }
            TimelineHoverPreview.shared.rest(on: view, target: target, in: timeline, anchor: view.bounds, alignLeading: leading)
        }
        feed.onLinkOpen = { [weak self] id, link in
            guard let self, let (target, timeline) = self.link(link, in: id) else { return }
            TimelineHoverPreview.shared.close()
            openLink(target, timeline)
        }
        feed.addViewAnchor.tooltipPlacement = .above
        feed.rowActions.tooltipPlacement = .above
    }

    private func link(_ link: ActivityFeedLink, in id: String) -> (MentionTarget, TimelineKey)? {
        guard presented, let session, let preview = groups.first(where: { $0.id == id })?.preview else { return nil }
        let target: MentionTarget
        switch link {
        case .sender:
            guard let actor = preview.actor else { return nil }
            target = .user(actor)
        case .pill(let index):
            guard preview.pills.indices.contains(index) else { return nil }
            target = preview.pills[index].target
        }
        switch preview.target {
        case .message(let room, _, _), .invitation(let room):
            return (target, TimelineKey(account: session.surface.key, room: room, thread: .main))
        case .invitationUnavailable:
            return nil
        }
    }

    /// The page header as Slack's Activity draws it: its title higher and further in, the tabs inside its band.
    private static func pageHeader() -> PageHeaderView {
        let header = PageHeaderView(title: L10n.activityInboxTitle())
        header.titleLeading = 16
        header.titleLineTop = 16
        header.title.textColor = FabricColor.color(.activityRowUnread)
        header.title.setVoiceOverHeading()
        return header
    }

    override func loadView() {
        view = feed
        render()
    }

    func chooseMentions() { choosePreset("mentions", reasons: .mentions) }

    func chooseThreads() {
        choosePreset("threads", reasons: .thread)
        focusRows()
    }

    private func choosePreset(_ id: String, reasons: ActivityReasons) {
        if views[id]?.hidden == true { showHiddenPreset(reasons) }
        else {
            if selected != id { select(id) }
            requestedPreset = reasons
        }
    }

    /// Keeps a hidden preset hidden while reproducing its predicate in All.
    private func showHiddenPreset(_ reasons: ActivityReasons) {
        selected = "all"
        query = baseline(of: selected)
        query.types = reasons
        density = views[selected]?.dense == true ? .dense : .detailed
        search = ""
        requestedPreset = nil
        changedQuery()
    }

    /// Keeps the current account's first page ready while the feed is out of the window.
    func prepare() {
        followChanges()
        if page == nil, reading == nil {
            refresh(quietly: true)
        }
    }

    func resume() {
        guard !presented, let session, session.ui.isLive else { return }
        cancelHiddenSearchRefresh()
        presented = true
        followChanges()
        if refreshOnPresentation || (page == nil && reading == nil) {
            refreshFromStoreChange()
        }
        if isViewLoaded, renderOnPresentation { render() }
        renderOnPresentation = false
        tasks.onNextTurn { [weak self, weak session] in
            guard let self, let session, self.presented else { return }
            self.followPortraits(for: session)
        }
    }

    private func followChanges() {
        guard following == nil, let session, session.ui.isLive else { return }
        let subscription = session.surface.feed.subscribe([.activityInbox, .membership, .summary, .accountData, .trust, .redactions, .roomListOrder, .spaceGraph])
        let clock = OpenedClock.continuous(of: timeSource)
        following = tasks.spawnCancellable { [weak self] in
            for await _ in subscription.wakeups {
                let records = subscription.drain()
                guard !records.isEmpty else { continue }
                guard let visible = self?.presented else { break }
                if !visible, let self {
                    let urgent: Set<InputKind> = self.search.isEmpty ? [.redactions] : [.redactions, .trust, .accountData]
                    let sensitive = records.contains { ChangeMatch.touches($0.changes, kinds: urgent) }
                    let activity = records.contains { ChangeMatch.touches($0.changes, kinds: [.activityInbox]) }
                    if !sensitive && !self.search.isEmpty && (activity || self.hiddenSearchRefresh != nil) {
                        self.coalesceHiddenSearchRefresh()
                        continue
                    }
                    if !sensitive && !activity {
                        self.refreshOnPresentation = true
                        continue
                    }
                }
                guard (try? await clock.sleep(for: .milliseconds(40))) != nil, !Task.isCancelled else { break }
                _ = subscription.drain()
                self?.refreshFromStoreChange()
            }
        }
    }

    /// A burst of messages should not search every retained notification once per message while the
    /// user is writing elsewhere. Start the first read immediately so a click on a new badge opens fresh
    /// results. Combine subsequent updates until a pause, a privacy change or the user returning.
    private func coalesceHiddenSearchRefresh() {
        if hiddenSearchRefresh == nil, reading == nil {
            refreshOnPresentation = false
            refresh(quietly: true)
        } else {
            refreshOnPresentation = true
        }
        cancelHiddenSearchRefresh()
        let clock = OpenedClock.continuous(of: timeSource)
        hiddenSearchRefresh = tasks.spawnCancellable { [weak self] in
            try? await clock.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, !self.presented else { return }
            self.hiddenSearchRefresh = nil
            if self.refreshOnPresentation { self.refreshFromStoreChange() }
        }
    }

    /// Cancel only the background timer. Presentation still owes a read until a new one is requested.
    private func cancelHiddenSearchRefresh() {
        hiddenSearchRefresh?.cancel()
        hiddenSearchRefresh = nil
    }

    /// Live traffic must not cancel a page just before it becomes usable.
    private func refreshFromStoreChange() {
        cancelHiddenSearchRefresh()
        refreshOnPresentation = false
        if reading != nil {
            refreshAfterRead = true
        } else {
            refresh(quietly: !presented)
        }
    }

    /// Removes interaction state and visible media without discarding the locally read feed.
    func hide() {
        presented = false
        if !readingBesideFeed.isEmpty {
            readingBesideFeed = []
            refreshOnPresentation = true
            renderOnPresentation = true
        }
        releaseArrivals()
        feed.clearActionHover()
        if let anchor = TimelineHoverPreview.shared.owner, anchor.isDescendant(of: feed) {
            TimelineHoverPreview.shared.close()
        }
        pendingNextUnreadOnly = nil
        if actionFailure != nil { renderOnPresentation = true }
        actionFailure = nil
        selectionRevision += 1
        popover?.close()
        popover = nil
        dismissRowMenu()
        for cancel in portraitRequests.values { cancel() }
        portraitRequests.removeAll()
    }

    func pause() {
        hide()
        cancelHiddenSearchRefresh()
        searchFeedback?.cancel()
        searchFeedback = nil
        refreshOnPresentation = true
        revision += 1
        following?.cancel()
        following = nil
        reading?.cancel()
        reading = nil
        loadingMore = false
        portraits.removeAll()
        fallbackPortraits.removeAll()
    }

    func lock() {
        pause()
        readingOlder?.cancel()
        readingOlder = nil
        olderAwaitingRows = nil
        olderMentions = .notAsked
        importingHistory = false
        replacingFilterResults = false
        page = nil
        groups = []
        opened = nil
        checked = [:]
        unreadInFrozenSelection = []
        selectionExpanded = false
        search = ""
        views.removeAll()
        savedOrder.removeAll()
        badges = nil
        render()
    }

    /// A direct visit starts a new pass through the feed. History and a
    /// return from a conversation keep the notification the person opened.
    func enterFeed() {
        if checked.isEmpty { activationAnchor = nil }
        feed.focusOnEntry()
    }

    func focusRows() {
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
        if let activationAnchor { feed.focusRow(activationAnchor) }
    }

    func searchFeed() { feed.focusSearch() }
    func pauseReadingHover() { feed.pauseReadingHover() }

    /// True while the feed's native control, rather than the source conversation, owns the keyboard.
    var ownsKeyboardFocus: Bool {
        guard let responder = FormKit.window(of: view)?.firstResponder as? NSView else { return false }
        return feed.containsControl(responder)
    }

    /// Finds the adjacent visible activity in the shown query without wrapping at its ends.
    func adjacentActivity(_ step: TraversalStep, unreadOnly: Bool) -> String? {
        let rows = visibleGroups
        let focused = (keyboardTarget as? NSTableView)?.selectedRow
        let current = focused.flatMap { rows.indices.contains($0) ? $0 : nil }
            ?? opened.flatMap { id in rows.firstIndex { $0.id == id } }
        let match: (ActivityGroup) -> Bool = { !unreadOnly || self.displayedUnread($0) > 0 }
        switch step {
        case .next: return rows.dropFirst((current ?? -1) + 1).first(where: match)?.id
        case .previous: return rows.prefix(current ?? rows.count).last(where: match)?.id
        }
    }

    /// Opens the matching activity and keeps the feed row available for keyboard return.
    func stepActivity(_ step: TraversalStep, unreadOnly: Bool) {
        guard let id = adjacentActivity(step, unreadOnly: unreadOnly) else {
            guard step == .next, page?.more != nil, !readFailed else { return }
            pendingNextUnreadOnly = unreadOnly
            perform(.nextPage)
            return
        }
        pendingNextUnreadOnly = nil
        perform(.open(id))
        feed.focusRow(id)
    }

    func canStep(_ step: TraversalStep, unreadOnly: Bool) -> Bool {
        adjacentActivity(step, unreadOnly: unreadOnly) != nil || (step == .next && !readFailed && page?.more != nil)
    }

    func updateStyle(contrast: ContrastSetting, textScale: CGFloat) {
        guard self.contrast != contrast || feed.style.scale != textScale else { return }
        self.contrast = contrast
        feed.updateStyle(.fabric(contrast: contrast, textScale: textScale))
    }

    func detailClosed() {
        opened = nil
        if !readingBesideFeed.isEmpty {
            readingBesideFeed = []
            refresh()
        }
        render()
    }

    /// History never activates a row. A group may have gained new members while
    /// the reader was away, and those members haven't been seen by the reader.
    func restoreDetail(_ id: String) {
        opened = id
        activationAnchor = id
        render()
    }

    private func refresh(more: Bool = false, quietly: Bool = false) {
        guard let session, session.ui.isLive else { return }
        refreshAfterRead = false
        revision += 1
        let read = revision
        let readsAtStart = pendingReads
        let reader = session.surface.readers
        let inbox = inbox
        var query = readingQuery
        if more { query.after = page?.more }
        let request = query
        let keep = more || replacingFilterResults ? 0 : groups.count
        let previousBadges = badges
        let matching = ActivityFeedCopy.search(search, locale: .current)
        let builtIn = Set(ActivityInboxMetrics.builtInViews)
        #if DEBUG
        let searchClock = OpenedClock.continuous(of: timeSource)
        let timing = ProcessInfo.processInfo.environment
        let delayedSearch = SuiteMark(bundle: .main) == .suite("gui") &&
            ((matching != nil && timing["FABRIC_SUITE_DELAY_ACTIVITY_SEARCH"] == "1") ||
             (replacingFilterResults && timing["FABRIC_SUITE_DELAY_ACTIVITY_FILTERS"] == "1"))
        #endif
        reading?.cancel()
        reading = tasks.spawnCancellable { [weak self, weak session] in
            defer {
                if let self, read == self.revision {
                    self.reading = nil
                    if self.refreshAfterRead { self.refreshFromStoreChange() }
                }
            }
            do {
                #if DEBUG
                if delayedSearch { try await searchClock.sleep(for: .seconds(2)) }
                #endif
                let (page, saved, badges, importing) = try await reader.read { snapshot throws(StoreFailure) in
                    let saved = try ActivitySavedView.read(in: snapshot)
                    let custom = saved.filter { !builtIn.contains($0.id) }
                    let importing = if case .running(let progress) = try snapshot.migrationJob(ActivityHistoryMigration.id) {
                        progress.fraction.total > 0
                    } else { false }
                    let next = try inbox.read(request, matching: matching, keepingAtLeast: keep,
                                              views: custom, reusing: previousBadges, in: snapshot)
                    return (next.page, saved, next.badges, importing)
                }.value
                guard let self, let session, session.ui.isLive, !Task.isCancelled, read == self.revision else { return }
                self.applySavedViews(saved)
                guard read == self.revision else { return }
                let canHold = !more && self.presented && !self.replacingFilterResults && self.pendingNextUnreadOnly == nil
                self.replacingFilterResults = false
                if !more {
                    self.pendingReads = self.pendingReads.filter { readsAtStart[$0.key] != $0.value }
                }
                self.page = page
                self.importingHistory = importing
                if let waiting = self.olderAwaitingRows, let version = waiting.shownAt, version.commitSeq <= page.commit {
                    self.olderMentions = waiting.older
                    self.olderAwaitingRows = nil
                }
                self.badges = badges
                self.installGroups(page.groups, more: more, canHold: canHold)
                if let subject = self.rowMenuGroup, self.group(subject.id) != subject { self.dismissRowMenu() }
                if let opened = self.opened, self.group(opened)?.open == .invitationUnavailable {
                    self.opened = nil
                    self.closeUnavailableTarget()
                }
                self.failedPageRequest = nil
                self.loadingMore = false
                if self.presented {
                    self.followPortraits(for: session)
                }
                if self.isViewLoaded {
                    self.render()
                } else {
                    self.renderOnPresentation = true
                }
                if let unreadOnly = self.pendingNextUnreadOnly {
                    self.pendingNextUnreadOnly = nil
                    self.stepActivity(.next, unreadOnly: unreadOnly)
                }
            } catch {
                guard let self, !Task.isCancelled, read == self.revision else { return }
                if quietly, !self.presented {
                    self.refreshOnPresentation = true
                    return
                }
                if self.replacingFilterResults {
                    self.groups = []
                    self.page = nil
                    self.replacingFilterResults = false
                }
                self.failedPageRequest = more
                self.pendingNextUnreadOnly = nil
                self.loadingMore = false
                self.render()
            }
        }
    }

    /// Arrivals can add a row or move an existing group to the top. Keep the target under the pointer,
    /// using fresh contents in the displayed order. A removal always takes effect immediately.
    private func installGroups(_ updated: [ActivityGroup], more: Bool, canHold: Bool) {
        if canHold, feed.pointingAtActions, !groups.isEmpty, updated.count >= groups.count,
            !updated.elementsEqual(groups, by: { $0.id == $1.id }) {
            let byID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
            let refreshed = groups.compactMap { byID[$0.id] }
            if refreshed.count == groups.count {
                groups = refreshed
                holdArrivals()
                return
            }
        }
        arrivalHold?.cancel()
        arrivalHold = nil
        if more {
            let earlier = Set(groups.map(\.id))
            groups += updated.filter { !earlier.contains($0.id) }
        } else {
            groups = updated
        }
    }

    /// The full current order stays in page. Further arrivals do not extend the first deadline.
    private func holdArrivals() {
        guard arrivalHold == nil else { return }
        let clock = OpenedClock.continuous(of: timeSource)
        arrivalHold = tasks.spawnCancellable { [weak self] in
            try? await clock.sleep(for: RoomListReorderPolicy.pointerHold)
            if !Task.isCancelled { self?.releaseArrivals() }
        }
    }

    private func releaseArrivals() {
        guard let arrivalHold else { return }
        arrivalHold.cancel()
        self.arrivalHold = nil
        guard let page else { return }
        feed.clearActionHover()
        groups = page.groups
        if presented, let session { followPortraits(for: session) }
        if isViewLoaded { render() }
    }

    /// Reconciles definitions from this or another window without replacing a window's incidental filter choices.
    private func applySavedViews(_ saved: [ActivitySavedView]) {
        let previousSort = views[selected]?.query.oldestFirst
        views = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        savedOrder = saved.map(\.id).filter { !ActivityInboxMetrics.builtInViews.contains($0) }
        if let requestedPreset, views[selected]?.hidden == true {
            showHiddenPreset(requestedPreset)
            return
        }
        if selected != "all", views[selected]?.hidden == true || (!ActivityInboxMetrics.builtInViews.contains(selected) && views[selected] == nil) {
            select("all")
        } else if let preference = views[selected] {
            density = preference.dense ? .dense : .detailed
            if preference.query.oldestFirst != previousSort, preference.query.oldestFirst != query.oldestFirst {
                query.oldestFirst = preference.query.oldestFirst
                changedQuery()
            }
        }
    }

    /// Requests only portraits of loaded, accessible rows, releasing them when filters change or the feed closes.
    private func followPortraits(for session: AccountSession) {
        let actors = Set(groups.compactMap(\.preview.actor))
        fallbackPortraits = fallbackPortraits.filter { actors.contains($0.key) }
        // Pending invitations can reuse a known picture. Their stripped state
        // alone must never initiate a media request.
        let visible = Set(groups.compactMap { group -> MxcUri? in
            let preview = group.preview
            if case .invitation = preview.target, preview.invitation == .pending { return nil }
            return preview.avatar
        })
        portraits = portraits.filter { visible.contains($0.key) }
        for address in portraitRequests.keys where !visible.contains(address) {
            portraitRequests.removeValue(forKey: address)?()
            portraits.removeValue(forKey: address)
        }
        for address in visible where portraitRequests[address] == nil {
            portraitRequests[address] = session.avatars.requestPicture(address, pixels: ActivityInboxMetrics.portraitPixels) { [weak self] state in
                guard let self, case .ready(let portrait) = state else { return }
                self.portraits[address] = NSImage(cgImage: portrait, size: .zero)
                self.render()
            }
        }
    }

    private var readingQuery: ActivityQuery {
        var current = effectiveQuery
        current.reading = readingBesideFeed
        return current
    }

    private var effectiveQuery: ActivityQuery {
        var effective = query
        let base = baseline(of: selected)
        if !base.types.isEmpty {
            if effective.types.isEmpty {
                effective.types = base.types
            } else {
                let intersection = effective.types.intersection(base.types)
                if intersection.isEmpty { effective.rooms = [] }
                effective.types = intersection
            }
        }
        return effective
    }

    private func baseline(of tab: String) -> ActivityQuery {
        if let saved = views[tab]?.query { return saved }
        var initial = ActivityQuery()
        switch tab {
        case "direct": initial.types = .direct
        case "mentions": initial.types = .mentions
        case "threads": initial.types = .thread
        default: break
        }
        return initial
    }

    /// Restores the selected view’s saved defaults; resetting may retain its current page during the read.
    private func select(_ tab: String, keepingPage: Bool = false) {
        selected = tab
        requestedPreset = nil
        query = baseline(of: tab)
        density = views[tab]?.dense == true ? .dense : .detailed
        if ActivityInboxMetrics.builtInViews.contains(tab) { query.types = [] }
        search = ""
        changedQuery(keepingPage: keepingPage)
    }

    /// Invalidates pending selections and reads when the query changes.
    private func changedQuery(keepingMatches: Bool = false, keepingPage: Bool = false) {
        readingBesideFeed = []
        arrivalHold?.cancel()
        arrivalHold = nil
        dismissRowMenu()
        selectionRevision += 1
        checked = [:]
        unreadInFrozenSelection = []
        selectionExpanded = false
        loadingMore = false
        activationAnchor = nil
        pendingNextUnreadOnly = nil
        failedPageRequest = nil
        actionFailure = nil
        replacingFilterResults = keepingPage && page != nil
        if replacingFilterResults {
            refresh()
            return
        }
        let hadResults = !groups.isEmpty || searchFeedback != nil
        if keepingMatches {
            if let match = ActivityFeedCopy.search(search, locale: .current) { groups.removeAll { !match($0.preview) } }
        } else {
            groups = []
        }
        page = nil
        if keepingMatches && hadResults && groups.isEmpty {
            // The old IDs are already gone. Give the local read one short chance to replace the
            // painted page directly. Success, failure and another query all supersede this timer.
            if searchFeedback == nil {
                let clock = OpenedClock.continuous(of: timeSource)
                searchFeedback = tasks.spawnCancellable { [weak self] in
                    try? await clock.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self else { return }
                    self.searchFeedback = nil
                    self.render()
                }
            }
        } else {
            render()
        }
        refresh()
    }

    private func perform(_ action: ActivityFeedAction) {
        releaseArrivals()
        // The outgoing page is still painted while the store resolves new filters. Never apply a new predicate's
        // bulk or row operation to those outgoing IDs.
        if replacingFilterResults {
            switch action {
            case .check, .mark, .clear, .more, .checkPage, .selectAll, .markCheckedRead, .clearChecked, .nextPage: return
            default: break
            }
        }
        switch action {
        case .selectTab(let tab):
            // The outgoing view's rows stay until the new view's are read, as Slack's tabs never blank the list.
            if tab != selected { select(tab, keepingPage: true) }
            else if checked.isEmpty { enterFeed() }
        case .addView: showViewChoices()
        case .settings: showSettingsMenu()
        case .showAllActivity:
            if selected != "all" { select("all") } else { select("all", keepingPage: true) }
        case .showUnreadMessages:
            guard let session, session.activityPage === self, session.drawsInWindow, presented else { return }
            session.showUnreads()
        case .filters:
            if let popover, popover.content is ActivityFiltersController { popover.close() }
            else { showFilters() }
        case .toggleUnreads:
            query.unreadOnly.toggle()
            if query.unreadOnly { query.cleared = false }
            changedQuery(keepingPage: true)
        case .search(let text):
            guard search != text else { return }
            search = text
            changedQuery(keepingMatches: true)
        case .setDensity(let density): setDensity(density)
        case .reset: select(selected, keepingPage: true)
        case .retry:
            let retry = actionFailure?.retry
            actionFailure = nil
            if let retry { render(); retry() } else { refresh(more: failedPageRequest == true) }
        case .open(let id): openSource(id, as: .detail)
        case .reply(let id): openSource(id, as: .reply)
        case .check(let id, let range):
            guard let group = group(id) else { return }
            let groups = visibleGroups
            selectionRevision += 1
            selectionExpanded = false
            if range, let previous = activationAnchor, let start = groups.firstIndex(where: { $0.id == previous }),
                let end = groups.firstIndex(where: { $0.id == id })
            {
                for row in groups[min(start, end)...max(start, end)] { checked[row.id] = Set(row.members) }
            } else if checked.removeValue(forKey: id) == nil {
                checked[id] = Set(group.members)
            }
            activationAnchor = id
            render()
        case .mark(let id, let unread):
            if let group = group(id), !query.cleared, !unread || group.preview.reaction == nil {
                submit(unread ? .unread : .read, ids: Set(group.members))
            }
        case .clear(let id):
            if let group = group(id) { submit(query.cleared ? .restore : .clear, ids: Set(group.members)) }
        case .more(let id): showRowActions(id)
        case .checkPage:
            selectionRevision += 1
            selectionExpanded = false
            let page = currentSelectionPage
            if page.allSatisfy({ checked[$0.id] != nil }) {
                for row in page { checked[row.id] = nil }
            } else {
                for row in page { checked[row.id] = Set(row.members) }
            }
            render()
        case .selectAll: selectAll()
        case .markCheckedRead:
            submitSelection(.read)
        case .clearChecked:
            submitSelection(query.cleared ? .restore : .clear)
        case .cancelSelection: clearSelection()
        case .nextPage:
            guard !loadingMore, page?.more != nil else { return }
            loadingMore = true
            let requestedAt = revision
            tasks.spawn { [weak self] in
                guard let self, self.loadingMore, self.revision == requestedAt, self.page?.more != nil else { return }
                self.render()
                self.refresh(more: true)
            }
        case .loadOlderMentions: loadOlderMentions()
        }
    }

    private func openSource(_ id: String, as action: ActivitySourceAction) {
        pendingNextUnreadOnly = nil
        guard let group = group(id), group.open != .invitationUnavailable else { return }
        if query.unreadOnly, action != .home, session?.activityPage === self, case .message = group.preview.target {
            readingBesideFeed.formUnion(group.members)
        }
        opened = id
        activationAnchor = id
        render()
        openTarget(group, action)
    }

    private var showsMentionHistory: Bool {
        let types = effectiveQuery.types
        return !query.unreadOnly && !query.cleared && types.contains(.otherHighlight) && types.subtracting(.mentions).isEmpty
    }

    /// Show the server's history boundary only after the last local page.
    private var mentionHistory: (notice: String?, action: String?) {
        guard showsMentionHistory, let page, page.more == nil else { return (nil, nil) }
        switch olderMentions {
        case .notAsked: return (L10n.mentionsOlderNotLoaded(), L10n.activityInboxLoadOlderMentions())
        case .loading: return (L10n.mentionsOlderLoading(), nil)
        case .more: return (nil, L10n.activityInboxLoadOlderMentions())
        case .failed: return (L10n.mentionsOlderFailed(), L10n.mentionsOlderRetry())
        case .unsupported: return (L10n.activityInboxOlderUnavailable(), nil)
        case .none: return (nil, nil)
        }
    }

    private func loadOlderMentions() {
        guard showsMentionHistory, let session, session.ui.isLive else { return }
        let token: String?
        switch olderMentions {
        case .notAsked: token = nil
        case .more(let next): token = next
        case .failed(let resumeFrom): token = resumeFrom
        case .loading, .none, .unsupported: return
        }
        let loader = session.surface.mentions
        olderMentions = .loading
        render()
        readingOlder = tasks.spawnCancellable { [weak self] in
            let result = await loader.fetchOlder(from: token)
            guard let self, self.session?.ui.isLive == true, !Task.isCancelled else { return }
            self.readingOlder = nil
            if let version = result.shownAt, self.page.map({ $0.commit < version.commitSeq }) ?? true {
                self.olderAwaitingRows = result
                if self.following != nil { self.refresh() }
            } else {
                self.olderMentions = result.older
                self.render()
            }
        }
    }

    /// Saves a per-view display choice while preserving its saved filters.
    private func setDensity(_ density: ActivityFeedDensity) {
        self.density = density
        let label = tabs().first { $0.id == selected }?.title ?? L10n.activityInboxAll()
        var view = views[selected] ?? ActivitySavedView(id: selected, title: UserText(label), query: baseline(of: selected))
        view.dense = density == .dense
        store(view)
        render()
    }

    /// All windows observe the same account-owned change feed when a definition is saved.
    private func store(_ view: ActivitySavedView, then finished: @escaping () -> Void = {}) {
        guard let session else { return }
        let owner = session.surface.owner
        session.ui.spawn { [weak self] _ in
            do {
                try await owner.write { txn throws(StoreFailure) in try view.save(in: &txn) }
                guard let self, self.session?.ui.isLive == true else { return }
                self.views[view.id] = view
                if !ActivityInboxMetrics.builtInViews.contains(view.id), !self.savedOrder.contains(view.id) { self.savedOrder.append(view.id) }
                finished()
            } catch {
                self?.reportFailure(L10n.activityInboxSaveViewFailed()) { [weak self] in self?.store(view, then: finished) }
            }
        }
    }

    /// The 50-group page at the top of the viewport. Selecting another page keeps the existing checked groups.
    private var currentSelectionPage: ArraySlice<ActivityGroup> {
        let rows = visibleGroups
        return rows[feed.selectionPage(groupCount: rows.count)]
    }

    private func clearSelection() {
        selectionRevision += 1
        checked = [:]
        unreadInFrozenSelection = []
        selectionExpanded = false
        render()
    }

    private func selectAll() {
        guard let session, session.ui.isLive, let commit = page?.commit else { return }
        let reader = session.surface.readers
        let inbox = inbox
        let query = readingQuery
        let predicate = ActivityFeedCopy.search(search, locale: .current)
        selectionRevision += 1
        let selection = selectionRevision
        session.ui.spawn { [weak self] _ in
            do {
                let selectionState = try await reader.read { snapshot throws(StoreFailure) in
                    try inbox.frozenSelection(query, through: commit, matching: predicate, in: snapshot)
                }.value
                guard let self, self.selectionRevision == selection, self.session?.ui.isLive == true, !Task.isCancelled else { return }
                self.checked = selectionState.members
                self.unreadInFrozenSelection = selectionState.unreadGroups
                self.selectionExpanded = true
                self.render()
            } catch {
                if let self, self.selectionRevision == selection {
                    self.reportFailure(L10n.activityInboxSelectFailed()) { [weak self] in self?.selectAll() }
                }
            }
        }
    }

    /// Leaves the frozen selection available for retry when a local command could not be durably queued.
    private func submitSelection(_ disposition: ActivityDisposition) {
        let selection = selectionRevision
        submit(disposition, ids: Set(checked.values.joined())) { [weak self] in
            guard let self, self.selectionRevision == selection else { return }
            self.clearSelection()
        }
    }

    private func submit(_ disposition: ActivityDisposition, ids: Set<String>, afterEnqueue: (@MainActor @Sendable () -> Void)? = nil) {
        guard !ids.isEmpty, let session, session.ui.isLive else { return }
        let commands = session.surface.commands
        let request = UUID()
        if disposition == .read {
            for id in ids { pendingReads[id] = request }
            render()
        } else if disposition == .unread {
            for id in ids { pendingReads[id] = nil }
        }
        session.ui.spawn { [weak self] _ in
            do {
                _ = try await commands.submit(Command(ActivityAttentionCommand(disposition, ids: ids), lane: .independent, origin: .ui))
                afterEnqueue?()
            } catch {
                if disposition == .read {
                    self?.pendingReads = self?.pendingReads.filter { $0.value != request } ?? [:]
                }
                let message = switch disposition {
                case .clear: L10n.activityInboxClearFailed()
                case .restore: L10n.activityInboxRestoreFailed()
                case .read, .unread: L10n.activityInboxMarkFailed()
                }
                self?.reportFailure(message) { [weak self] in self?.submit(disposition, ids: ids, afterEnqueue: afterEnqueue) }
            }
        }
    }

    private func reportFailure(_ message: String, retry: @escaping () -> Void) {
        actionFailure = (message, retry)
        render()
    }

    private func group(_ id: String) -> ActivityGroup? { groups.first { $0.id == id } }

    func unreadConversationsChanged() {
        guard selected == "all", search.isEmpty, groups.isEmpty || query.unreadOnly && !groups.contains(where: { displayedUnread($0) > 0 }) else { return }
        if presented { render() } else { renderOnPresentation = true }
    }

    private var visibleGroups: [ActivityGroup] {
        guard query.unreadOnly else { return groups }
        return groups.filter { displayedUnread($0) > 0 || !readingBesideFeed.isDisjoint(with: $0.members) }
    }

    private func render() {
        searchFeedback?.cancel()
        searchFeedback = nil
        let rows = visibleGroups
        let count = checked.count
        let currentPage = currentSelectionPage
        let selection: NSControl.StateValue = count == 0 ? .off : (currentPage.allSatisfy { checked[$0.id] != nil } ? .on : .mixed)
        let refined = effectiveQuery != baseline(of: selected) || !search.isEmpty
        let typeCount = query.types.contains(.mentions) ? query.types.subtracting(.mentions).rawValue.nonzeroBitCount + 1 : query.types.rawValue.nonzeroBitCount
        let filterCount = typeCount + query.scopes.count + (query.cleared ? 1 : 0)
            + (query.vipOnly ? 1 : 0) + (query.senders == .all ? 0 : 1)
        let historyUnknown = !query.cleared && !query.unreadOnly && (importingHistory || (showsMentionHistory && olderMentions.mayHaveMore))
        let history = mentionHistory
        let historyNotice = importingHistory && !query.cleared ? L10n.activityInboxImportingHistory() : history.notice
        let failureMessage = actionFailure?.message ?? (readFailed ? L10n.activityInboxLoadFailed() : nil)
        let matchingUnread = rows.contains { displayedUnread($0) > 0 && checked[$0.id] != nil }
            || !unreadInFrozenSelection.intersection(checked.keys).subtracting(rows.map(\.id)).isEmpty
        let filtered = selected != "all" || filterCount > 0 || !search.isEmpty
        let caughtUp = failureMessage == nil && !filtered && !query.cleared && !historyUnknown
        let unread = caughtUp && rows.isEmpty && session?.activityPage === self ? session?.unreadConversations ?? 0 : 0
        let emptyMessage = if failureMessage != nil || query.cleared { "" }
            else if let historyNotice { historyNotice }
            else if filtered || unread > 0 { "" }
            else { L10n.activityInboxEmptyHint() }
        let unreadLink = unread == 1 ? L10n.activityInboxUnreadOne() : L10n.activityInboxUnreadMany(count: unread)
        let narrowed = filtered || query.unreadOnly
        feed.show(
            ActivityFeedState(
                tabs: tabs(), selectedTab: selected, rows: entries(rows), density: density, unreadOnly: query.unreadOnly,
                activeFilterCount: filterCount, filterNames: filterCount > 0 ? Self.filterNames(query) : [], cleared: query.cleared,
                checkedCount: count, pageCheck: selection, canMarkRead: matchingUnread,
                isLoading: page == nil && failureMessage == nil, canLoadMore: !readFailed && !loadingMore && page?.more != nil, query: search,
                emptyTitle: failureMessage ?? (!search.isEmpty ? L10n.activityInboxNoMatches() : query.cleared ? L10n.activityInboxNoCleared()
                    : (historyUnknown ? L10n.activityInboxNoVisible() : filtered ? L10n.activityInboxNoMatches() : L10n.activityInboxCaughtUp())),
                emptyMessage: emptyMessage, scope: filterCount > 0 ? filterTotals : nil,
                filteredRowCount: page?.matchingGroups,
                selectAllOffered: !selectionExpanded && count > 0 && (page?.matchingGroups ?? 0) > count,
                canReset: refined,
                notices: rows.isEmpty ? nil : failureMessage ?? historyNotice,
                olderMentionsAction: history.action, retryTitle: failureMessage == nil ? nil : L10n.searchTryAgain(),
                oldestFirst: query.oldestFirst, emptyEmoji: caughtUp && unread == 0 ? "✅" : nil,
                emptyLink: narrowed ? L10n.activityFeedShowAll() : nil, unreadMessagesLink: unread > 0 ? unreadLink : nil))
    }

    private func tabs() -> [ActivityFeedTab] {
        let tabCounts = badges?.tabs
        let defaults: [String: (String, NSImage?, ActivityBadge?)] = [
            "all": (L10n.activityInboxAll(), nil, badges?.all),
            "direct": (L10n.railDirectMessages(), IconOutline.directMessages.image(side: 16), tabCounts?.directs),
            "mentions": (L10n.railMentions(), IconOutline.mentions.image(side: 16), tabCounts?.mentions),
            "threads": (L10n.menuThreads(), IconOutline.threads.image(side: 16), tabCounts?.threads),
        ]
        return (ActivityInboxMetrics.builtInViews + savedOrder).compactMap { id in
            guard views[id]?.hidden != true else { return nil }
            let tab = defaults[id] ?? views[id].map { (ActivityFeedCopy.title($0.title), nil, badges?.saved[id]) }
            guard let (title, image, mark) = tab else { return nil }
            let count: Int
            if case .count(let exact) = mark { count = exact } else { count = 0 }
            return ActivityFeedTab(id: id, title: title, image: image, unread: count, showsUnreadDot: mark == .dot)
        }
    }

    /// The rows, each day's first under the day's name after the first row, as Slack's date headings.
    private func entries(_ groups: [ActivityGroup]) -> [ActivityFeedRow] {
        let now = TimeFormatter.date(of: timeSource.mac.now())
        let today = Self.dayStamp(of: now).map(TranscriptToday.known) ?? .unknown
        var previous: DayStamp?
        // These images are read-only in the feed. Keep sharing confined to this one
        // presentation so a later locale, appearance or symbol change takes effect.
        var glyphs: [ActivityReasons: NSImage] = [:]
        // A filtered feed might contain just one of two contacts. Keep the
        // distinction the person already saw in Home or DMs.
        var contacts: [UserId: String] = [:]
        for item in session?.list.displayed ?? [] {
            if let peer = item.directPeer, let address = item.addressLabel {
                contacts[peer] = address.compact
            }
        }
        let ambiguous = DisplayNames.ambiguousIDs(groups.compactMap { group -> (UserId, String)? in
            guard let actor = group.preview.actor, let label = group.preview.actorLabel else { return nil }
            switch label {
            case .name(let text): return (actor, ActivityFeedCopy.title(text))
            case .userId(let id): return (actor, id.rawValue)
            }
        })
        return groups.enumerated().map { index, group in
            var row = entry(group, now: now, glyphs: &glyphs)
            if let actor = group.preview.actor, row.senderID == nil, ambiguous.contains(actor) || contacts[actor] != nil {
                row.senderID = actor.rawValue
                row.shortSenderID = contacts[actor]
            }
            let time = Date(timeIntervalSince1970: Double(group.preview.time.milliseconds) / 1000)
            let day = Self.dayStamp(of: time)
            if index > 0, let day, day != previous {
                row.heading = DayDividerLabel.text(of: DaySeparatorItem(day: day, text: time.formatted(date: .complete, time: .omitted)), today: today, locale: .current)
            }
            previous = day
            return row
        }
    }

    private static func dayStamp(of date: Date) -> DayStamp? {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return try? DayStamp(year: year, month: month, day: day)
    }

    /// The row's time as Slack's: the time today, Yesterday, else the day, written out in the detailed layout.
    private func timeText(_ time: Date, now: Date) -> String {
        if Calendar.current.isDate(time, inSameDayAs: now) { return time.formatted(date: .omitted, time: .shortened) }
        guard let day = Self.dayStamp(of: time), let today = Self.dayStamp(of: now) else { return time.formatted(date: .abbreviated, time: .omitted) }
        switch DayDividerLabel.inSentence(day, today: .known(today), locale: .current) {
        case .today: return time.formatted(date: .omitted, time: .shortened)
        case .yesterday: return L10n.timelineYesterday()
        case .on(let words):
            guard density == .dense else { return words }
            let parts = words.split(separator: " ", maxSplits: 1)
            let month = time.formatted(.dateTime.month(.abbreviated))
            return parts.count == 2 && Locale.current.language.languageCode == .english ? "\(month) \(parts[1])" : words
        }
    }

    private func displayedUnread(_ group: ActivityGroup) -> Int {
        guard group.unread > 0, !pendingReads.isEmpty else { return group.unread }
        return group.members.allSatisfy { pendingReads[$0] != nil } ? 0 : group.unread
    }

    private func entry(_ group: ActivityGroup, now: Date, glyphs: inout [ActivityReasons: NSImage]) -> ActivityFeedRow {
        let preview = group.preview
        let available = preview.target != .invitationUnavailable
        let room = available ? RoomListText.title(RoomTitle(preview.roomLabel, locale: .current), locale: .current) : L10n.activityInboxInvitations()
        let sender: String
        switch preview.actorLabel {
        case .name(let name): sender = ActivityFeedCopy.title(name)
        case .userId(let user): sender = user.rawValue
        case nil: sender = room
        }
        let reason = selected == "mentions" ? ActivityReasons.mentions : selected == "threads" ? .thread
            : selected == "direct" ? .direct : preview.reasons
        let isInvitation = preview.reasons.contains(.invitation)
        let context = isInvitation || !available ? "" : Self.context(reason, room: room, group: group)
        let subject = preview.threadSubject.map { L10n.activityInboxSubject(topic: $0) }
        let time = Date(timeIntervalSince1970: Double(preview.time.milliseconds) / 1000)
        let body = isInvitation && available ? L10n.activityInboxInvitation(room: room) : ActivityFeedCopy.snippet(preview)
        let reply = preview.reaction.map { body.isEmpty ? L10n.activityInboxReacted(emoji: $0) : L10n.activityInboxReactionPreview(emoji: $0, message: body) } ?? body
        // A search can find the question rather than the answer. Give the
        // matching words the same space and emphasis as a match in the reply.
        let inReply = matchingTerm(in: reply)
        let inSubject = inReply == nil ? subject.flatMap { matchingTerm(in: $0) } : nil
        let lead = if let subject, inSubject != nil { subject + (density == .dense ? "  ·  " : "\n") } else { "" }
        // As with the first line of a thread, the question belongs above
        // the new words. A later correction must always have its own line.
        let earlier: String?
        if search.isEmpty, let first = group.precedingText.first {
            earlier = density == .dense ? L10n.activityInboxSubject(topic: first)
                : group.precedingText.map(ActivityFeedCopy.title).joined(separator: "  ·  ")
        } else {
            earlier = nil
        }
        let text = lead + reply
        let pills = ActivityFeedCopy.pills(preview.pills, of: body, in: text)
        let emphasis = preview.reaction == nil ? [] : Self.reactionDescription(in: reply, quoting: body).map {
            NSRange(location: $0.location + lead.utf16.count, length: $0.length)
        }
        let status: String? = switch preview.invitation {
        case .pending:
            switch group.reply {
            case .none: nil
            case .wroteLast: L10n.activityInboxWroteLast()
            case .latest: L10n.activityInboxReplied()
            case .earlier: group.unread > 0 ? nil : L10n.activityInboxRepliedEarlier()
            }
        case .joined: L10n.detailsGroupJoined()
        case .declined: L10n.designToastInvitationDeclined()
        }
        let glyph = isInvitation ? ActivityReasons.invitation : reason
        if glyphs[glyph] == nil { glyphs[glyph] = ActivityFeedCopy.glyph(glyph, label: context) }
        var row = ActivityFeedRow(
            id: group.id, sender: sender, senderID: isInvitation ? preview.actor?.rawValue : nil,
            invitationRoom: isInvitation && available ? room : nil, context: context, preview: text, pills: pills,
            time: timeText(time, now: now),
            unread: displayedUnread(group), total: group.members.count, opened: opened == group.id,
            checked: checked[group.id] != nil,
            avatar: portrait(for: preview), reason: glyphs[glyph],
            absoluteTime: time.formatted(date: .complete, time: .shortened), status: status, hasSenderLink: preview.actor != nil,
            threadSubject: inSubject == nil ? subject ?? earlier : nil, reactionEmphasis: emphasis, sourceBadge: preview.reasons.contains(.app) ? L10n.agentsActivityApp() : nil,
            allowsMarkUnread: preview.reaction == nil, searchMatch: inReply ?? inSubject)
        if reason == .direct, group.isOneToOne, preview.reaction == nil, case .message(_, _, nil) = preview.target {
            row.isDirectMessage = true
            // The selected tab already names the source. Keep it in the spoken row.
            if selected == "direct" { row.reason = nil }
        }
        return row
    }

    private func matchingTerm(in line: String) -> NSRange? {
        guard !search.isEmpty else { return nil }
        for term in search.split(whereSeparator: \.isWhitespace) {
            if let hit = line.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
                return NSRange(hit, in: line)
            }
        }
        return nil
    }

    /// Keeps the localized reaction description bold even where the quote comes first.
    private static func reactionDescription(in text: String, quoting body: String) -> [NSRange] {
        let words = text as NSString
        let quote = words.range(of: body, options: .backwards)
        guard !body.isEmpty, quote.location != NSNotFound else {
            return [NSRange(location: 0, length: words.length)]
        }
        return [NSRange(location: 0, length: quote.location),
                NSRange(location: NSMaxRange(quote), length: words.length - NSMaxRange(quote))].filter { $0.length > 0 }
    }

    private func portrait(for preview: ActivityPreview) -> NSImage {
        // A filter releases the feed's subscriptions. The account can still
        // have the exact picture, including on the first frame back.
        if let address = preview.avatar {
            if let image = portraits[address] { return image }
            if let saved = session?.avatars.keptPhoto(address) {
                let image = NSImage(cgImage: saved, size: .zero)
                portraits[address] = image
                return image
            }
        }
        guard let actor = preview.actor else { return unknownPortrait }
        if let image = fallbackPortraits[actor] { return image }
        let image = AvatarContent.defaultAvatar(userID: actor).image(side: 36)
        fallbackPortraits[actor] = image
        return image
    }

    private static func context(_ reasons: ActivityReasons, room: String, group: ActivityGroup) -> String {
        if !reasons.intersection(.mentions).isEmpty {
            if group.isOneToOne { return L10n.activityInboxDirectMention() }
            if group.isDirect { return L10n.activityInboxGroupMention(room: room) }
            return L10n.activityInboxMention(room: room)
        }
        if reasons.contains(.thread) {
            if group.isOneToOne { return L10n.activityInboxDirectThread() }
            if group.isDirect { return L10n.activityInboxGroupThread(room: room) }
            return L10n.activityInboxThread(room: room)
        }
        if reasons.contains(.direct) { return L10n.activityInboxDirect() }
        if reasons.contains(.reaction) {
            if group.isOneToOne { return L10n.activityInboxDirectReaction() }
            if group.isDirect { return L10n.activityInboxGroupReaction(room: room) }
            return L10n.activityInboxReaction(room: room)
        }
        return L10n.activityInboxPost(room: room)
    }
}

/// Menus take their anchor from the shared feed. Typing in search and clicking checkbox actions never activate a row.
extension ActivityInboxController {
    private static var typeOptions: [(String, String, ActivityReasons)] {
        [
            ("direct", L10n.railDirectMessages(), .direct), ("mentions", L10n.railMentions(), .mentions),
            ("threads", L10n.menuThreads(), .thread), ("posts", L10n.activityInboxRoomPosts(), .roomPost),
            ("reactions", L10n.activityInboxReactions(), .reaction), ("invitations", L10n.activityInboxInvitations(), .invitation),
            ("apps", L10n.activityInboxApps(), .app), ("reminders", L10n.activityInboxReminders(), .reminder),
        ]
    }

    private static var mentionOptions: [(String, String, ActivityReasons)] {
        [
            ("personal", L10n.activityInboxFilterYou(), .personalMention), ("broadcast", L10n.activityInboxFilterEveryone(), .roomMention),
            ("keyword", L10n.activityInboxFilterKeywords(), .keyword), ("highlight", L10n.activityInboxFilterOtherHighlights(), .otherHighlight),
        ]
    }

    /// The filter button uses the same names and grouping as its checklist.
    private static func filterNames(_ query: ActivityQuery) -> [String] {
        var names: [String] = []
        if !query.types.isEmpty {
            for (_, title, reason) in Self.typeOptions where !query.types.intersection(reason).isEmpty {
                if reason == .mentions, !query.types.contains(.mentions) {
                    names += Self.mentionOptions.compactMap { query.types.contains($0.2) ? $0.1 : nil }
                } else {
                    names.append(title)
                }
            }
        }
        if query.cleared { names.append(L10n.activityInboxCleared()) }
        if query.vipOnly { names.append(L10n.listSectionFavourites()) }
        switch query.senders {
        case .all: break
        case .people: names.append(L10n.activityInboxPeople())
        case .apps: names.append(L10n.activityInboxAutomated())
        }
        if !query.scopes.isEmpty { names.append(L10n.activityInboxScopePicker()) }
        return names
    }

    /// A partly read or changing list cannot supply an exact total. The rail
    /// follows separate notification preferences, so the badge needn't be a superset.
    private var filterTotals: String? {
        guard let page, page.more == nil, page.matchingGroups == groups.count,
            !replacingFilterResults, !readFailed, !importingHistory, pendingReads.isEmpty, !query.cleared,
            case .count(let badge) = page.badge else { return nil }
        let shown = groups.reduce(0) { $0 + $1.unread }
        return L10n.activityFeedFilteredUnread(shown: shown, badge: badge)
    }

    private func showFilters() {
        let options = Self.typeOptions
        let leaves = Self.mentionOptions
        let symbols = ["posts": "number"]
        let glyphs: [String: ActivityFilterLook.Glyph] = ["reactions": .reaction, "apps": .apps, "reminders": .reminder]
        let slack: [String: IconOutline] = ["direct": .directMessages, "mentions": .mentions, "threads": .threads, "invitations": .paperPlane]
        /// Applies the filter menu’s optical size to a template symbol.
        func icon(_ name: String) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: ActivityFilterLook.glyphSize, weight: .regular))
        }
        let baseline = baseline(of: selected).types
        let controller = ActivityFiltersController(style: feed.style)
        var expanded = false
        func update(_ query: ActivityQuery, in controller: ActivityFiltersController) {
            var values: [ActivityFacetOption] = []
            for (key, label, mask) in options where baseline.isEmpty || !baseline.intersection(mask).isEmpty {
                let checks = query.types.intersection(mask)
                let state: NSControl.StateValue = checks.isEmpty ? .off : checks == mask ? .on : .mixed
                values.append(ActivityFacetOption(id: key, title: label, state: state, expanded: key == "mentions" ? expanded : nil,
                                                  icon: slack[key]?.image(side: 20) ?? glyphs[key]?.image ?? symbols[key].flatMap(icon)))
                if key == "mentions", expanded {
                    for (id, title, leaf) in leaves where baseline.isEmpty || baseline.contains(leaf) {
                        values.append(ActivityFacetOption(id: id, title: title, state: query.types.contains(leaf) ? .on : .off, indentation: 1))
                    }
                }
            }
            let extras = [
                ActivityFacetOption(id: "cleared", title: L10n.activityInboxCleared(), state: query.cleared ? .on : .off, icon: IconOutline.eraser.image(side: 20)),
            ]
            controller.show(values, extras: extras, senders: Int(query.senders.rawValue), canCreate: query != ActivityQuery() || !baseline.isEmpty)
        }
        update(query, in: controller)
        controller.checklist.onDisclosure = { [weak self, weak controller] id in
            guard id == "mentions", let self, let controller else { return }
            expanded.toggle()
            update(self.query, in: controller)
        }
        controller.checklist.onCheck = { [weak self, weak controller] id in
            guard let self, let controller else { return }
            if id == "cleared" {
                self.query.cleared.toggle()
                self.query.unreadOnly = false
            } else if let mask = (options + leaves).first(where: { $0.0 == id })?.2 {
                if self.query.types.contains(mask) { self.query.types.subtract(mask) } else { self.query.types.formUnion(mask) }
            }
            update(self.query, in: controller)
            self.changedQuery(keepingPage: true)
        }
        controller.additional.onCheck = controller.checklist.onCheck
        controller.onSender = { [weak self, weak controller] index in
            guard let self, let controller, let senders = ActivitySenderFilter(rawValue: Int64(index)) else { return }
            self.query.senders = senders
            update(self.query, in: controller)
            self.changedQuery(keepingPage: true)
        }
        controller.onCreate = { [weak self] in self?.saveView() }
        controller.onChangePicker = { [weak self] in self?.showScopePicker() }
        showPopover(controller, at: feed.filterAnchor)
    }

    /// Scope choices close the filter list while they are open and update its matching query in place.
    private func showScopePicker() {
        guard let session else { return }
        let picker = ActivityFiltersController(style: feed.style, seeksScopes: true)
        let reader = session.surface.readers
        var choices: [ActivityScope: String] = [:]
        var catalogLoaded = false
        var search = ""
        func update(_ checked: Set<ActivityScope>, picker: ActivityFiltersController) {
            let all = Set(choices.keys).union(checked)
            let labels: [(scope: ActivityScope, label: String)] = all.map { scope in
                (scope, choices[scope] ?? L10n.activityInboxScopeUnavailable())
            }
            let matching = labels.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }
            let values = matching.sorted { left, right in
                if left.label == right.label { return left.scope.storedID < right.scope.storedID }
                return left.label.localizedStandardCompare(right.label) == .orderedAscending
            }
            let emptyMessage = if !catalogLoaded || !values.isEmpty { "" }
                else if all.isEmpty { L10n.activityInboxNoScopes() }
                else { L10n.activityInboxNoMatchingScopes() }
            picker.show(values.map { ActivityFacetOption(id: $0.scope.storedID, title: $0.label, state: checked.contains($0.scope) ? .on : .off) },
                        emptyMessage: emptyMessage)
        }
        picker.onChangePicker = { [weak self] in self?.showFilters() }
        picker.onSearch = { [weak self, weak picker] text in
            guard let self, let picker else { return }
            search = text.trimmingCharacters(in: .whitespacesAndNewlines)
            update(self.query.scopes, picker: picker)
        }
        picker.checklist.onCheck = { [weak self, weak picker] id in
            guard let self, let picker else { return }
            let scope = ActivityScope(storedID: id)
            if self.query.scopes.remove(scope) == nil { self.query.scopes.insert(scope) }
            update(self.query.scopes, picker: picker)
            self.changedQuery(keepingPage: true)
        }
        showPopover(picker, at: feed.filterAnchor)
        picker.focusSearch()
        session.ui.spawn { [weak self, weak picker] _ in
            do {
                let catalog = try await reader.read { snapshot throws(StoreFailure) in try ActivityScopeChoice.read(in: snapshot) }.value
                guard let self, let picker, self.popover?.content === picker, !Task.isCancelled else { return }
                catalogLoaded = true
                choices = Dictionary(uniqueKeysWithValues: catalog.map { ($0.scope, Self.scopeLabel($0)) })
                update(self.query.scopes, picker: picker)
            } catch {
                if !Task.isCancelled {
                    self?.reportFailure(L10n.activityInboxScopesFailed()) { [weak self] in self?.showFilters() }
                }
            }
        }
    }

    /// Uses the same names as Home, with a generic label when a saved scope is no longer accessible.
    private static func scopeLabel(_ choice: ActivityScopeChoice) -> String {
        if let title = choice.roomName { return RoomListText.title(RoomTitle(title, locale: .current), locale: .current) }
        if let tag = choice.tagLabel { return tag }
        switch choice.scope {
        case .section(.invites): return L10n.listSectionInvitations()
        case .section(.favourites): return L10n.listSectionFavourites()
        case .section(.rooms): return L10n.listSectionRooms()
        case .section(.lowPriority): return L10n.listSectionLowPriority()
        default: return L10n.activityInboxScopeUnavailable()
        }
    }

    /// Slack's settings menu under the header's ⋮: the sort order, then every notification setting.
    private func showSettingsMenu() {
        dismissRowMenu()
        let menu = NSMenu()
        let heading = NSMenuItem(title: L10n.activityFeedSortHeading(), action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        add(L10n.activityInboxNewest(), to: menu, selected: !query.oldestFirst) { [weak self] in self?.sort(oldest: false) }
        add(L10n.activityInboxOldest(), to: menu, selected: query.oldestFirst) { [weak self] in self?.sort(oldest: true) }
        menu.addItem(.separator())
        add(L10n.activityFeedAllNotificationSettings(), to: menu) { [weak self] in self?.showSettings() }
        rowMenu = MenuCard.show(menu, from: feed.settingsAnchor) { [weak self] _ in self?.rowMenu = nil }
    }

    private func sort(oldest: Bool) {
        query.oldestFirst = oldest
        let label = tabs().first { $0.id == selected }?.title ?? L10n.activityInboxAll()
        var view = views[selected] ?? ActivitySavedView(id: selected, title: UserText(label), query: baseline(of: selected))
        view.query.oldestFirst = oldest
        store(view)
        changedQuery()
    }

    private func showViewChoices() {
        dismissRowMenu()
        let menu = NSMenu()
        add(L10n.activityInboxNewWindow(), to: menu) { [weak self] in self?.detach() }
        add(L10n.activityInboxSaveView(), to: menu) { [weak self] in self?.saveView() }
        if !ActivityInboxMetrics.builtInViews.contains(selected) {
            add(L10n.activityInboxRenameView(), to: menu) { [weak self] in self?.saveView(renaming: true) }
            add(L10n.activityInboxRemoveView(), to: menu) { [weak self] in self?.removeCurrentView() }
        }
        for id in ActivityInboxMetrics.builtInViews where id != "all" {
            let label = builtInTitle(id)
            add(label, to: menu, selected: views[id]?.hidden != true) { [weak self] in self?.toggleVisibility(id) }
        }
        rowMenu = MenuCard.show(menu, from: feed.addViewAnchor) { [weak self] _ in self?.rowMenu = nil }
    }

    private func saveView(renaming: Bool = false) {
        let existing = renaming ? views[selected] : nil
        let filters = existing?.query ?? effectiveQuery
        let dense = existing?.dense ?? (density == .dense)
        var names = Self.filterNames(filters)
        if filters.unreadOnly { names.append(L10n.activityFeedUnreads()) }
        if names.isEmpty { names.append(L10n.activityInboxAllActivity()) }
        names.append(dense ? L10n.activityFeedDense() : L10n.activityFeedDetailed())
        let controller = ActivityViewNameController(
            title: existing.map { ActivityFeedCopy.title($0.title) }, summary: names.joined(separator: " · "),
            excludesSearch: !renaming && !search.isEmpty)
        controller.isAvailable = { [weak self] label in
            guard let self else { return false }
            let names = self.views.values.filter { $0.id != existing?.id }.map { ActivityFeedCopy.title($0.title) }
                + ActivityInboxMetrics.builtInViews.map(self.builtInTitle)
            return !names.contains { $0.compare(label, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
        controller.cancel = { [weak self] in self?.popover?.close() }
        controller.save = { [weak self] label in
            guard let self else { return }
            let id = existing?.id ?? UUID().uuidString
            let saved = ActivitySavedView(id: id, title: UserText(label), query: filters, dense: dense)
            self.store(saved) { [weak self] in
                guard let self else { return }
                if renaming { self.render() } else { self.select(id) }
            }
            self.popover?.close()
        }
        showPopover(controller, at: feed.addViewAnchor)
        controller.focus()
    }

    private func showPopover(_ content: NSViewController, at anchor: NSView) {
        guard let session else { return }
        if let filters = content as? ActivityFiltersController, let window = FormKit.window(of: anchor), let screen = window.screen {
            let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            filters.maximumHeight = max(180, anchorFrame.minY - screen.visibleFrame.minY - CardPopover.gap - 4)
        }
        let existing = popover.flatMap { $0.content is ActivityFiltersController && content is ActivityFiltersController ? $0 : nil }
        if existing == nil {
            popover?.close()
            if content is ActivityFiltersController { FormKit.window(of: anchor)?.makeFirstResponder(anchor) }
        }
        let popup = existing ?? CardPopover(content: content)
        if let filters = content as? ActivityFiltersController {
            feed.filtersPresented = true
            popup.togglesFromAnchor = true
            popup.cornerRadius = ActivityFilterLook.cornerRadius
            filters.onResize = { [weak popup] size in popup?.resizeContent(to: size) }
            filters.onClose = { [weak popup] in popup?.close() }
            popup.onEscape = { [weak filters] in filters?.returnToFilters() ?? false }
        }
        if existing != nil {
            popup.replaceContent(with: content)
            return
        }
        popover = popup
        session.ui.show(popup, relativeTo: anchor.bounds, of: anchor, placement: .below, as: .activityInbox) { [weak self, weak popup] in
            if self?.popover === popup {
                self?.popover = nil
                self?.feed.filtersPresented = false
            }
        }
    }

    private func removeCurrentView() {
        guard let session, !ActivityInboxMetrics.builtInViews.contains(selected) else { return }
        let id = selected
        let owner = session.surface.owner
        session.ui.spawn { [weak self] _ in
            do {
                try await owner.write { txn throws(StoreFailure) in try ActivitySavedView.delete(id, in: &txn) }
                if self?.selected == id { self?.select("all") }
            } catch {
                self?.reportFailure(L10n.activityInboxRemoveViewFailed()) { [weak self] in
                    if self?.selected == id { self?.removeCurrentView() }
                }
            }
        }
    }

    private func toggleVisibility(_ id: String) {
        var view = views[id] ?? ActivitySavedView(id: id, title: UserText(builtInTitle(id)), query: baseline(of: id))
        view.hidden.toggle()
        store(view) { [weak self] in
            guard let self else { return }
            if view.hidden && self.selected == id { self.select("all") }
            else { self.render() }
        }
    }

    private func builtInTitle(_ id: String) -> String {
        switch id {
        case "direct": L10n.railDirectMessages()
        case "mentions": L10n.railMentions()
        case "threads": L10n.menuThreads()
        default: L10n.activityInboxAll()
        }
    }

    private func showRowActions(_ id: String) {
        guard let group = group(id), let session else { return }
        dismissRowMenu()
        let reader = session.surface.readers
        let user = session.surface.account.userId
        let inbox = inbox
        let cleared = query.cleared
        rowMenuRead = tasks.spawnCancellable { [weak self, weak session] in
            do {
                let (members, follows) = try await reader.read { snapshot throws(StoreFailure) in
                    let members = cleared && group.members.count > 1 ? try inbox.clearedMembers(of: group, in: snapshot) : []
                    let follows: Bool?
                    if case .message(let room, _, .some(let root)) = group.open {
                        follows = try ActivityPreferences.follows(root, in: room, by: user, snapshot: snapshot)
                    } else {
                        follows = nil
                    }
                    return (members, follows)
                }.value
                guard let self, session?.ui.isLive == true, !Task.isCancelled,
                    self.query.cleared == cleared, self.group(id) == group
                else { return }
                self.presentRowMenu(group, cleared: cleared, members: members, follows: follows)
            } catch {
                if !Task.isCancelled {
                    self?.reportFailure(L10n.activityInboxActionsFailed()) { [weak self] in self?.showRowActions(id) }
                }
            }
        }
    }

    /// Closes the menu and cancels its reader when the visible group, query or account changes.
    private func dismissRowMenu() {
        rowMenuRead?.cancel()
        rowMenuRead = nil
        rowMenu?.close(.cancelled)
        rowMenu = nil
        rowMenuGroup = nil
    }

    /// Retains the exact group selected before reading its individual restore and follow actions.
    private func presentRowMenu(_ group: ActivityGroup, cleared: Bool, members: [(String, ActivityPreview)], follows: Bool?) {
        let menu = NSMenu()
        if cleared {
            addRestore(group, members: members, to: menu)
        } else {
            let unread = displayedUnread(group) > 0
            let mark = unread ? L10n.activityInboxMarkRead() : L10n.activityInboxMarkUnread()
            if unread || group.preview.reaction == nil {
                add(mark, to: menu) { [weak self] in self?.perform(.mark(group.id, unread: !unread)) }
            }
            add(L10n.activityInboxClear(), to: menu) { [weak self] in self?.submit(.clear, ids: Set(group.members)) }
        }
        if group.open != .invitationUnavailable {
            if case .message(_, _, let thread) = group.open {
                let title = thread == nil && group.isDirect ? L10n.menuReply() : L10n.menuReplyInThread()
                add(title, to: menu) { [weak self] in self?.openSource(group.id, as: .reply) }
            }
            add(L10n.activityInboxOpenHome(), to: menu) { [weak self] in self?.openTarget(group, .home) }
        }
        if let follows, let session, case .message(let room, _, .some(let root)) = group.open {
            menu.addItem(session.activityThreadItem(root: root, room: room, follows: follows) { [weak self] in
                self?.reportFailure(L10n.activityInboxThreadFailed()) { [weak self] in self?.showRowActions(group.id) }
            })
        }
        rowMenu = MenuCard.show(menu, from: feed.sourceAnchor(for: group.id)) { [weak self] _ in
            self?.rowMenu = nil
            self?.rowMenuGroup = nil
        }
        if rowMenu != nil { rowMenuGroup = group }
    }

    /// A group can be restored at once or one occurrence at a time, using each member's current accessible preview.
    private func addRestore(_ group: ActivityGroup, members: [(String, ActivityPreview)], to menu: NSMenu) {
        guard members.count > 1 else {
            add(L10n.activityInboxRestore(), to: menu) { [weak self] in self?.submit(.restore, ids: Set(group.members)) }
            return
        }
        let restore = NSMenuItem(title: L10n.activityInboxRestore(), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        add(L10n.activityInboxAll(), to: submenu) { [weak self] in self?.submit(.restore, ids: Set(group.members)) }
        submenu.addItem(.separator())
        for (id, preview) in members {
            let text = ActivityFeedCopy.snippet(preview).replacingOccurrences(of: "\n", with: " ")
            let time = Date(timeIntervalSince1970: Double(preview.time.milliseconds) / 1000)
            let title = text.isEmpty ? time.formatted(date: .abbreviated, time: .standard) : String(text.prefix(80))
            add(title, to: submenu) { [weak self] in self?.submit(.restore, ids: [id]) }
        }
        restore.submenu = submenu
        menu.addItem(restore)
    }

    private func add(_ title: String, to menu: NSMenu, selected: Bool = false, action: @escaping () -> Void) {
        menu.addItem(NSMenuItem(title: title, selected: selected, perform: action))
    }
}

/// Only Return or Save commits a name. Tabbing between controls, losing the
/// key window and cancelling must never create or rename a saved view.
final class ActivityViewNameController: ProgrammaticViewController {
    let name: FormTextBox
    let confirm = FormKit.dialogButton(L10n.activityInboxSave(), style: .green)
    private let feedback = FormKit.label("", font: FormKit.helpFont, ink: .metaText)
    private let heading: String
    private let summary: String
    private let hint: String
    var isAvailable: (String) -> Bool = { _ in false }
    var save: (String) -> Void = { _ in }
    var cancel: () -> Void = {}

    init(title: String?, summary: String, excludesSearch: Bool) {
        heading = title == nil ? L10n.activityInboxCreateView() : L10n.activityInboxRenameView()
        name = FormTextBox(dialogInput: title ?? "", placeholder: L10n.activityInboxViewName())
        self.summary = summary
        hint = excludesSearch ? L10n.activityInboxViewSearchExcluded() : L10n.activityInboxInvalidViewName()
        super.init()
        preferredContentSize = ActivityInboxMetrics.nameSize
    }

    override func loadView() {
        view = NSView()
        let title = FormKit.label(heading, font: FormKit.fieldLabelFont, ink: .nameText)
        let scope = FormKit.label(summary, font: FormKit.helpFont, ink: .metaText)
        scope.toolTip = summary
        name.field.setVoiceOverLabel(L10n.activityInboxViewName())
        name.onChange = { [weak self] _ in self?.validate() }
        name.onReturn = { [weak self] in self?.submit() }
        name.onEscape = { [weak self] in self?.cancel(); return true }
        confirm.target = self
        confirm.action = #selector(submit)
        let dismiss = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        dismiss.target = self
        dismiss.action = #selector(cancelPressed)
        let space = ActivityInboxMetrics.formSpacing
        let form = FormKit.column([title, scope, name, feedback], spacing: space)
        FormKit.fillWidth(form)
        let actions = FormKit.row([dismiss, confirm], spacing: space)
        view.addSubview(form)
        view.addSubview(actions)
        let inset = ActivityInboxMetrics.formInset
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            form.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            form.topAnchor.constraint(equalTo: view.topAnchor, constant: inset),
            actions.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -inset),
            actions.trailingAnchor.constraint(equalTo: form.trailingAnchor),
        ])
        validate()
    }

    func focus() { name.field.selectText(nil) }

    private var trimmed: String { name.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func validate() {
        let text = trimmed
        let fits = (1...60).contains(text.count)
        confirm.isEnabled = fits && isAvailable(text)
        let invalid = !confirm.isEnabled && !name.text.isEmpty
        feedback.stringValue = invalid ? (fits ? L10n.activityInboxDuplicateViewName() : L10n.activityInboxInvalidViewName()) : hint
        feedback.textColor = FabricColor.color(invalid ? .failure : .metaText)
        name.field.setAccessibilityHelp(feedback.stringValue)
    }

    @objc private func cancelPressed() { cancel() }

    @objc private func submit() {
        validate()
        guard confirm.isEnabled else { return }
        save(trimmed)
    }
}

extension AccountSession {
    /// The thread header and Activity row offer the same account's follow choice.
    func activityThreadItem(root: EventId, room: RoomId, follows: Bool, onFailure: @escaping @MainActor () -> Void) -> NSMenuItem {
        let title = follows ? L10n.activityInboxUnfollowThread() : L10n.activityInboxFollowThread()
        return NSMenuItem(title: title) { [weak self] in
            guard let self else { return }
            let owner = surface.owner
            ui.spawn { _ in
                do {
                    try await owner.write { txn throws(StoreFailure) in
                        try ActivityPreferences.setFollow(follows ? .off : .followed, root: root, room: room, in: &txn)
                    }
                } catch {
                    onFailure()
                }
            }
        }
    }
}
