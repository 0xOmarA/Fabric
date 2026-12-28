internal import AppKit
internal import FabricComponents
package import FabricAPI
package import FabricCore
internal import FabricMedia
internal import FabricRichText
package import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
package import FabricTextLayout

/// What follows the viewport (ES 1.8.5, 1.8.12): the visible rows reported to the attention publisher, history asked
/// for near the window's ends, the lines of the rows about to be drawn, media interest, announcements of new messages,
/// and the underline of the link under a pointer the rows moved under.
extension TimelineViewController {
    /// The viewport moved or the rows changed under it.
    func viewportChanged() {
        if !applyingUpdate, followsLiveEdge {
            model?.followLiveEndAfterOpening()
        }
        placeReadMarkerLabel()
        placeUnreadBar()
        updateAbovePills()
        reportVisibility()
        askForHistory()
        prepareVisibleText()
        environment.media?.viewportChanged(frames: rowFrames(in: mediaRange), viewport: scrollView.contentView.documentVisibleRect)
        followPreviews()
        followLinkUnderPointer()
        uploadVisibilityChanged()
        if let threadRootAboveViewport {
            threadRootAboveViewport(table.numberOfRows > 0 && table.rect(ofRow: 0).maxY <= scrollView.contentView.documentVisibleRect.minY)
        }
        reportVisibleThreads()
    }

    /// Asks for the link previews of the messages near the viewport, in the shown room's encryption and for the shown
    /// account's access (a guest's rows never ask, ES 1.4.7).
    func followPreviews() {
        guard let previews = environment.previews, model != nil else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * TimelineLinkPreviews.nearScreens)
        let scope = previewScope(in: rowContext)
        previews.viewportChanged(frames: rowFrames(in: near), viewport: viewport, room: scope.room, roomSetting: scope.roomSetting, access: scope.access)
    }

    /// The same scoped decision governs reads, existing cards and later replies.
    private func previewScope(in context: TimelineRowContext) -> TimelineLinkPreviews.Scope {
        let access: TokenAccess = context.capabilities.availability(of: .linkPreviews) == .offered ? .member : .guest
        return .init(room: PreviewRoomEncryption(context.room.encryption), roomSetting: context.room.previewSetting, access: access)
    }

    /// Reconciles the full table before height measurement. The viewport alone decides which retained permits to read.
    func reconcilePreviews(in items: [TimelineItem], context: TimelineRowContext) -> IndexSet {
        guard let previews = environment.previews else { return [] }
        let changed = previews.reconcile(items, scope: previewScope(in: context))
        guard !changed.isEmpty else { return [] }
        return IndexSet(items.indices.filter { changed.contains(items[$0].id) })
    }

    /// The person changed link preview settings. Current rows lose revoked cards together at the same scroll anchor.
    package func linkPreviewSettingsChanged() {
        previewsChanged(in: reconcilePreviews(in: displayed, context: rowContext))
        followPreviews()
    }

    /// Reports the rows at least half visible, with the instants they became so, and whether the newest row is visible
    /// (no extra layout pass: the row frames are the table's).
    func reportVisibility() {
        guard let model else {
            return
        }
        guard attention == .reported else {
            environment.publisher.timelineChanged(.none, in: environment.slot)
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let visible = visibility.update(rowFrames(in: viewport), viewport: viewport, at: environment.clock.now())
        let facts = visible.compactMap { TimelineRowHeader.visibleFact(of: $0.item, in: model.room, since: $0.since) }
        let atLiveEnd: Bool =
            switch model.content {
            case .loaded(let loaded), .failedKeeping(let loaded, _):
                switch loaded.value.liveEdge {
                case .continuous, .gapAtEnd, .sealed: true
                case .notAtLiveEnd: false
                }
            case .loading, .failed: false
            }
        let newestVisible = displayed.last.map { last in visible.contains { $0.item.id == last.id } } ?? false
        let edge: LiveEdgeVisibility = atLiveEnd && newestVisible ? .visible : .scrolledAway
        environment.publisher.timelineChanged(
            .showing(VisibleTimeline(account: model.account, room: model.room, thread: model.thread, liveEdge: edge, rows: facts)), in: environment.slot)
    }

    /// Asks for history near the viewport (ES 1.8.5): fills the gap row within 1.5 screens of the viewport that is nearest
    /// to it, wherever it sits in the window (its first row included), from the side the reader comes to it; asks the
    /// model for older rows when the viewport's top comes within 1.5 screens of a window whose first row is not a gap
    /// (growing or moving the window), and for newer rows near the bottom of a window that does not reach the live end,
    /// once per update each (an update of the rows or a new read of the model's window, which may draw the same rows).
    /// A window that draws no row at all asks too: its stored rows may all draw nothing (hidden activity lines), and the
    /// model grows it through them (`TimelineModel.loadOlder()`). Nothing is asked while an update is applied: it asks
    /// from the position it ends at, and nothing while the list is held for swapping between two sets of rows on its
    /// own (`ListLoopAlarm`) until the person acts. Older and newer rows are asked for only while the table shows the
    /// model's last read: between a read and the frame that draws it, the table's edges are those of the window before,
    /// and a gap request that ended then asked the model to move a window it had not drawn yet (a linked message that
    /// left the screen after it landed, 2026-11-22); the frame that draws the read asks again.
    func askForHistory(scrollingBy points: CGFloat = 0) {
        guard let model, !applyingUpdate, !loopAlarm.held else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let distance = viewport.height * Self.paginationDistance
        // A fast gesture can cross 1.5 screens before the server page reaches the list. Look ahead
        // about 16 wheel samples in the direction of travel, capped at four screens. Ordinary scrolling
        // already asks from the bounds change. Never project a landing or an anchor correction.
        let lead = min(abs(points) * 16, viewport.height * 4)
        if points != 0, lead <= distance { return }
        let above = points > 0 ? lead : distance
        let below = points < 0 ? lead : distance
        let near = NSRect(x: viewport.minX, y: viewport.minY - above, width: viewport.width, height: viewport.height + above + below)
        if !displayed.isEmpty, let next = gapToFill(near: viewport, within: near) {
            requestGap(next.gap, reading: next.reading)
        }
        guard drawnReads == model.windowReads else {
            return
        }
        let asked = AskedAt.update(rows: revision, window: model.windowReads)
        let topIsGap = if case .gap = displayed.first?.content { true } else { false }
        if near.minY < 0, !topIsGap, olderAsked != asked {
            olderAsked = asked
            statistics.olderRequests += 1
            model.loadOlder()
        }
        if near.maxY > table.rowsHeight, newerAsked != asked {
            newerAsked = asked
            model.loadNewer()
        }
    }

    /// The gap row within `near` nearest to the actual viewport that may be asked for now, with the way the reader comes
    /// to it: from below (reading up) when its middle is above the viewport's, else from above. A gap may be asked for
    /// when no request of it is loading or failed, the server can fill it, and the rows changed since its last request
    /// began, so a request that brought nothing is not sent again until something changes (no loop).
    private func gapToFill(near viewport: NSRect, within near: NSRect) -> (gap: HistoryGap, reading: ReadingDirection)? {
        let range = table.rows(in: near)
        let candidates = (range.lowerBound..<range.upperBound).compactMap { index -> (HistoryGap, CGFloat, ReadingDirection)? in
            guard displayed.indices.contains(index), case .gap(let item) = displayed[index].content,
                item.fill != .unavailable, gapRequests[item.gap] == nil,
                gapAsked[item.gap] != revision
            else {
                return nil
            }
            let rect = table.rect(ofRow: index)
            let separation = max(viewport.minY - rect.maxY, rect.minY - viewport.maxY, 0)
            return (item.gap, separation, rect.midY <= viewport.midY ? .up : .down)
        }
        return candidates.min { $0.1 < $1.1 }.map { (gap: $0.0, reading: $0.2) }
    }

    /// Fills `gap` through the account's pagination controller for a reader going `reading`, one request at a time (a
    /// thread's gap through `/relations`, DC 8.5); the pages arrive as commits and the window updates through the model
    /// like any other change, keeping the row the reader reads where it was. A gap the person `pressed` is asked for
    /// even while another gap of the window loads (the controller pages a room's gaps one after another): a press never
    /// does nothing (the owner's report of 2026-11-22).
    func requestGap(_ gap: HistoryGap, reading: ReadingDirection = .up, retrying: Bool = false, pressed: Bool = false) {
        guard let model, let history, pressed || !gapRequests.values.contains(where: { if case .loading = $0 { true } else { false } }),
            gapRequests[gap] == nil, let target = try? VisibleItemTarget(TimelineModel.pageTarget)
        else {
            return
        }
        gapRequests[gap] = .loading(gap)
        gapAsked[gap] = revision
        statistics.gapRequests += 1
        requestFrame()
        let shown = ObjectIdentifier(model)
        tasks.spawn { [weak self] in
            if retrying {
                await history.retryNow(gap)
            }
            let result = await history.paginate(gap.demand(target: target, reading: reading))
            self?.gapFinished(gap, result, shown: shown)
        }
    }

    /// Takes the end of a gap request: a gap the server cannot fill or a failing one keeps its state on the row, which
    /// says so and offers to try again; any other end clears it and asks for the next gap near the viewport (this one
    /// again once its pages changed the rows). Nothing is asked for a timeline no longer shown.
    private func gapFinished(_ gap: HistoryGap, _ result: PaginationResult, shown: ObjectIdentifier) {
        guard let model, ObjectIdentifier(model) == shown else {
            return
        }
        switch PaginationActivity.after(result, of: gap) {
        case .idle, .loading: gapRequests[gap] = nil
        case let activity: gapRequests[gap] = activity
        }
        if case .paged(let report) = result {
            Log.ui.notice("a timeline's gap request paged: \(cases: report.stop), \(report.placed, privacy: .public) placed")
        } else {
            Log.ui.notice("a timeline's gap request ended: \(cases: result)")
        }
        if Self.madeProgress(result), !Self.placedRows(result) {
            // A page of events the store already holds moves the gap on without changing a row: the gap is asked again
            // all the same, or it would wait for an unrelated change. A page that placed rows is asked again only once
            // they are shown and the gap is still within reach: asked now, from the rows of before the
            // page, the same gap went out again at once (the owner's report of 2026-11-22, "the next scroll loads again").
            gapAsked[gap] = nil
        }
        requestFrame()
        askForHistory()
        onHistoryRequestEnded()
    }

    /// Whether a request placed events that draw rows, which change the window's rows at its next read.
    static func placedRows(_ result: PaginationResult) -> Bool {
        if case .paged(let report) = result { report.visible > 0 } else { false }
    }

    /// Whether a request leaves its gap worth asking again: it placed events, stopped with the gap still open after
    /// pages that made progress (enough rows, the demand's budget, its one page), or found the gap changed under it (a
    /// sync rewrote it) and wrote nothing. A request that made no progress or found nothing to fill did not, and its gap
    /// waits for the rows to change before it is asked again (no loop; a non-progressing gap waits out the retry delay).
    /// One that placed rows is asked again only after they are shown (`gapFinished`).
    static func madeProgress(_ result: PaginationResult) -> Bool {
        guard case .paged(let report) = result else {
            return false
        }
        switch report.stop {
        case .targetReached, .budgetSpent, .pageDone: return true
        case .discardedStale: return true
        case .gapClosed, .boundary, .noProgress, .unavailable: return report.placed > 0
        }
    }

    /// Typesets the rows within a screen of the viewport whose lines are missing, off the main actor, and hands the
    /// lines to their views when they arrive.
    private func prepareVisibleText() {
        guard let model, let width = layoutWidth else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let resizing = isInLiveResize
        let range = table.rows(in: resizing ? viewport : viewport.insetBy(dx: 0, dy: -viewport.height))
        let items = (range.lowerBound..<range.upperBound).compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
        let layout = environment.textLayout
        let key = model.key
        let missing = layout.unprepared(items, in: key, width: width)
        guard !missing.isEmpty else { return }
        if resizing {
            // A height-only drag can expose new rows. Draw those now and save offscreen preparation for the final width.
            for row in missing { _ = layout.prepareTextNow(row, in: key) }
            showPreparedText()
            return
        }
        guard case .idle = prepareJob else { return }
        prepareJob = .running
        tasks.spawn { [weak self] in
            await layout.prepare(missing, in: key)
            guard let self else {
                return
            }
            self.prepareJob = .idle
            self.showPreparedText()
            self.prepareVisibleText()
        }
    }

    /// Hands prepared lines to the loaded row views that lack them.
    private func showPreparedText() {
        guard let model, let width = layoutWidth else {
            return
        }
        table.enumerateAvailableRowViews { view, index in
            guard let row = view as? TimelineRowView, row.textView.text == nil, displayed.indices.contains(index) else {
                return
            }
            let item = displayed[index]
            let measured = measuredWidth(of: item.id, fallback: width)
            row.showPrepared(environment.textLayout.preparedText(of: item, in: model.key, width: measured))
        }
    }

    /// Announces new messages from others in the focused room while the window is attended.
    func announce(_ arrivals: [TimelineItem]) {
        guard !arrivals.isEmpty, mayBeRead else { return }
        let senders = arrivals.compactMap { TimelineRowHeader.header(of: $0.content)?.senderLabel }
        environment.announcer.messagesArrived(senders, from: table)
    }

    /// The range of rows media interest covers: the viewport and four screens either side.
    private var mediaRange: NSRect {
        let viewport = scrollView.contentView.documentVisibleRect
        return viewport.insetBy(dx: 0, dy: -viewport.height * TimelineMediaInterest.releaseScreens)
    }

    /// The frames of the rows inside `rect`.
    func rowFrames(in rect: NSRect) -> [RowFrame] {
        let range = table.rows(in: rect)
        return (range.lowerBound..<range.upperBound).compactMap { index in
            displayed.indices.contains(index) ? RowFrame(item: displayed[index], rect: table.rect(ofRow: index)) : nil
        }
    }
}

/// Row actions, link activations and focus changes from the row views.
extension TimelineViewController: TimelineRowHandling {
    /// Load or Try Again on `item`'s picture tile: its source is asked now.
    package func retryMedia(of item: TimelineItem) {
        environment.media?.retry(item.id)
    }

    /// The timeline shown now; nil while hidden.
    package var shownTimeline: TimelineKey? {
        model?.key
    }

    /// Loads a gap's history here; hands every other action to the app.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        guard let model else {
            return
        }
        switch action {
        case .loadMissing:
            if case .windowEdge(let edge) = item.content {
                // Keep the visible message beside the pressed history control in place.
                pressedEdge = edge
                switch edge {
                case .older: model.showOlderStretch()
                case .newer: model.showNewerStretch()
                }
                return
            }
            guard case .gap(let gap) = item.content else {
                return
            }
            let retrying: Bool
            switch gapRequests[gap.gap] {
            case .failing, .unavailable, .idle:
                gapRequests[gap.gap] = nil
                retrying = true
            case .loading, .none:
                retrying = gap.fill == .retrying
            }
            requestGap(gap.gap, reading: readingDirection(toward: item.id), retrying: retrying, pressed: true)
        case .pollDetails:
            // The window opens the popover, springing from the poll's answers.
            let row = shownRowView(of: item.id) as? TimelineRowView
            interact(.pollDetails, on: item, anchor: row?.pollDetailsAnchor ?? row)
        case .viewReactions:
            showReactions(of: item)
        case .showMessage:
            // Shown in this timeline only, never stored (`UnverifiedDeviceHold`).
            guard let event = item.shownEvent else {
                return
            }
            model.showFromUnverifiedDevice(event)
        case .reply, .react, .replyInThread, .edit, .copy, .copyLink, .forward, .pin, .unpin, .delete, .viewSource, .report, .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore,
            .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway, .deleteUnsent, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac, .saveToFile, .cancelUpload, .dismissNotice, .open, .openInMaps, .endPoll,
            .markUnreadFromHere:
            actions?.perform(action, on: item, in: model.key)
        }
    }

    /// The way the reader comes to the row `id`: up when its middle is above the viewport's (or it is not shown), else
    /// down.
    private func readingDirection(toward id: TimelineRowID) -> ReadingDirection {
        guard let index = index(of: id) else {
            return .up
        }
        return table.rect(ofRow: index).midY <= scrollView.contentView.documentVisibleRect.midY ? .up : .down
    }

    /// Opens a preview's link through the app, as a click on the same link in the message's text does.
    package func openPreview(_ url: PreviewURL, on item: TimelineItem) {
        guard let link = try? LinkURL(url.text), case .link(let target, _) = RichInline.link(link, [.text(url.text)]) else {
            return
        }
        open(.link(target))
    }

    /// Hides one preview of `item`'s message for good.
    package func hidePreview(_ url: PreviewURL, on item: TimelineItem) {
        environment.previews?.hide(url, in: item.id)
    }

    /// A row still in the shown timeline can act only under its current rules.
    package func startSetup(_ action: IntroSetup, in room: RoomId) {
        guard let model, model.key.room == room, case .known(let intro) = rowContext.intro, intro.room == room,
            intro.setup.contains(action), action.isOffered(to: model.capabilities.current, in: model.roomCapabilities.current)
        else { return }
        onIntroSetup(action, model)
    }

    /// Opens a link or pill through the app.
    package func open(_ target: RegionTarget) {
        guard let model else {
            return
        }
        actions?.open(target, in: model.key)
    }

    /// The root's time in its own thread card is Slack's "Open in channel": a link to the root in the conversation.
    package func timeIsLink(of item: TimelineItem) -> Bool {
        guard case .thread(let root) = model?.key.thread else {
            return false
        }
        return item.shownEvent == root
    }

    /// The thread card's root's time was clicked: the conversation shows the root, through the same path as a link to
    /// that message, so it scrolls to it.
    package func timeClicked(of item: TimelineItem) {
        guard let model, case .thread(let root) = model.key.thread, item.shownEvent == root else {
            return
        }
        open(.mention(.event(.id(model.key.room), root, via: []), action: nil))
    }

    /// Records which row an assistive application focused.
    package func accessibilityFocusChanged(_ row: TimelineRowID, focus change: RowFocus) {
        defer { placeUnreadLandingCover() }
        switch change {
        case .focused:
            focus = .accessibility(row)
        case .unfocused:
            if focus == .accessibility(row) {
                focus = .none
            }
        }
    }

    /// Conversation › Reply ⌘R on the message the menu's items act on (`messageItemsRow`).
    @objc package func replyToMessage(_ sender: Any?) {
        performOnMessageItemsRow(.reply)
    }

    /// Conversation › Reply in Thread ⇧⌘R on the message the menu's items act on. Its name is not the menu's
    /// `replyInThread(_:)`, so the item reaches the window's menu router whatever has focus, never this controller
    /// first (DESIGN.md 3.29.10).
    @objc package func replyInThreadToMessage(_ sender: Any?) {
        performOnMessageItemsRow(.replyInThread)
    }

    /// Conversation › Add Reaction ⌘T on the message the menu's items act on.
    @objc package func reactToMessage(_ sender: Any?) {
        performOnMessageItemsRow(.react)
    }

    /// The row the Conversation menu's message items act on (DESIGN.md 3.29.4): the keyboard-selected row, or the last
    /// message when none is selected; nil when the transcript shows no message.
    package var messageItemsRow: Int? {
        if displayed.indices.contains(table.selectedRow) {
            return table.selectedRow
        }
        return displayed.lastIndex { item in
            if case .message = item.content { true } else { false }
        }
    }

    /// Whether the row the message items act on offers `action`.
    package func messageItemsRowOffers(_ action: TimelineRowAction) -> Bool {
        guard let row = messageItemsRow else {
            return false
        }
        return TimelineRowAction.available(for: displayed[row], in: rowContext).contains(action)
    }

    /// Performs `action` on the row the message items act on when it offers it.
    private func performOnMessageItemsRow(_ action: TimelineRowAction) {
        guard let row = messageItemsRow, messageItemsRowOffers(action) else {
            return
        }
        perform(action, on: displayed[row])
    }
}
