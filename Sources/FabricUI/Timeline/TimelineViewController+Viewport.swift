internal import AppKit
package import FabricAPI
internal import FabricCore
internal import FabricMedia
internal import FabricRichText
package import FabricPresentation
internal import FabricRuntime
internal import FabricSync
package import FabricTextLayout

/// What follows the viewport (ES 1.8.5, 1.8.12): the visible rows reported to the attention publisher, history asked
/// for near the window's ends, the lines of the rows about to be drawn, media interest, announcements of new messages,
/// and the underline of the link under a pointer the rows moved under.
extension TimelineViewController {
    /// The viewport moved or the rows changed under it.
    func viewportChanged() {
        updateAbovePills()
        reportVisibility()
        askForHistory()
        prepareVisibleText()
        environment.media?.viewportChanged(frames: rowFrames(in: mediaRange), viewport: scrollView.contentView.documentVisibleRect)
        followPreviews()
        followLinkUnderPointer()
    }

    /// Asks for the link previews of the messages near the viewport, in the shown room's encryption and for the shown
    /// account's access (a guest's rows never ask, ES 1.4.7).
    func followPreviews() {
        guard let previews = environment.previews, model != nil else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * TimelineLinkPreviews.nearScreens)
        let access: TokenAccess = rowContext.capabilities.availability(of: .linkPreviews) == .offered ? .member : .guest
        previews.viewportChanged(frames: rowFrames(in: near), viewport: viewport, room: PreviewRoomEncryption(rowContext.room.encryption), access: access)
    }

    /// The person changed the link preview settings: every card goes or comes under the new settings.
    package func linkPreviewSettingsChanged() {
        environment.previews?.settingsChanged()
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
                switch loaded.output.liveEdge {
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

    /// Asks the model for older history when the viewport's top comes within 1.5 screens of the window's top, for newer
    /// rows near the bottom of a window that does not reach the live end (once per update each), and fills a gap
    /// inside the window that comes within 1.5 screens of the viewport (ES 1.8.5).
    private func askForHistory() {
        guard let model, !displayed.isEmpty else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let distance = viewport.height * Self.paginationDistance
        if viewport.minY < distance, olderAsked != .revision(revision) {
            olderAsked = .revision(revision)
            statistics.olderRequests += 1
            model.loadOlder()
        }
        if table.bounds.height - viewport.maxY < distance, newerAsked != .revision(revision) {
            newerAsked = .revision(revision)
            model.loadNewer()
        }
        let near = viewport.insetBy(dx: 0, dy: -distance)
        for frame in rowFrames(in: near) {
            guard case .gap(let gap) = frame.item.content, frame.item.id != displayed.first?.id else {
                continue
            }
            requestGap(gap.gap)
            return
        }
    }

    /// Fills `gap`, a gap inside the window, through the account's pagination controller, one request at a time (a
    /// thread's gap through `/relations`, DC 8.5); the pages arrive as commits and the window updates through the
    /// model like any other change.
    func requestGap(_ gap: HistoryGap) {
        guard let history, !gapRequests.values.contains(where: { if case .loading = $0 { true } else { false } }),
            gapRequests[gap] == nil, let target = try? VisibleItemTarget(TimelineModel.pageTarget)
        else {
            return
        }
        gapRequests[gap] = .loading(gap)
        statistics.gapRequests += 1
        requestFrame()
        tasks.spawn { [weak self] in
            let result = await history.paginate(gap.demand(target: target))
            self?.gapFinished(gap, result)
        }
    }

    /// Takes the end of a gap request: a gap the server cannot fill or a failing one keeps its state on the row; any
    /// other end clears it, so a gap that remains near the viewport is asked for again.
    private func gapFinished(_ gap: HistoryGap, _ result: PaginationResult) {
        switch PaginationActivity.after(result, of: gap) {
        case .idle, .loading: gapRequests[gap] = nil
        case let activity: gapRequests[gap] = activity
        }
        requestFrame()
    }

    /// Typesets the rows within a screen of the viewport whose lines are missing, off the main actor, and hands the
    /// lines to their views when they arrive.
    private func prepareVisibleText() {
        guard let model, let width = layoutWidth else {
            return
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height))
        let items = (range.lowerBound..<range.upperBound).compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
        let missing = environment.textLayout.unprepared(items, in: model.key, width: width)
        guard !missing.isEmpty, case .idle = prepareJob else {
            return
        }
        prepareJob = .running
        let layout = environment.textLayout
        let key = model.key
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
            row.showPrepared(environment.textLayout.preparedText(of: displayed[index], in: model.key, width: width))
        }
    }

    /// Announces new messages from others in the focused room while the window is attended.
    func announce(_ arrivals: [TimelineItem]) {
        guard !arrivals.isEmpty, case .keyAndVisible = environment.publisher.windowState else {
            return
        }
        let messages = arrivals.compactMap { item in TimelineRowHeader.header(of: item.content).map { NewMessage(sender: $0.senderLabel) } }
        environment.announcer.messagesArrived(messages, from: table)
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
    /// Loads a gap's history here; hands every other action to the app.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        guard let model else {
            return
        }
        switch action {
        case .loadMissing:
            guard case .gap(let gap) = item.content, item.id != displayed.first?.id else {
                model.loadOlder()
                return
            }
            if case .failing = gapRequests[gap.gap] {
                gapRequests[gap.gap] = nil
            }
            requestGap(gap.gap)
        case .showMessage:
            // Shown in this timeline only, never stored (`UnverifiedDeviceHold`).
            guard case .item(.event(let event)) = item.id else {
                return
            }
            model.showFromUnverifiedDevice(event)
        case .reply, .react, .replyInThread, .edit, .copy, .copyLink, .forward, .pin, .unpin, .delete, .viewSource, .report, .tryAgain, .sendAsFile, .learnMore,
            .contactAdministrator, .reviewDevices, .sendAnyway, .deleteUnsent, .openEncryptionSettings, .saveToFile, .cancelUpload, .dismissNotice, .open:
            environment.actions.perform(action, on: item, in: model.key)
        }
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

    /// Opens a link or pill through the app.
    package func open(_ target: RegionTarget) {
        guard let model else {
            return
        }
        environment.actions.open(target, in: model.key)
    }

    /// Records which row an assistive application focused.
    package func accessibilityFocusChanged(_ row: TimelineRowID, focus change: RowFocus) {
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
