package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricTextLayout

/// Anchored updates (ES 1.8.5): applying a new list of rows, a new width or a new row context without moving what the
/// user reads, and giving focus back to the same item when its view was replaced.
extension TimelineViewController {
    /// The member names the senders of `items` carry, which pills naming them show (`TimelineMentionNames`); the people
    /// the window's messages mention are named with them (`TimelineOutput.mentionedNames`, owner report R14).
    static func senderNames(in items: [TimelineItem]) -> [UserId: UserText] {
        var names: [UserId: UserText] = [:]
        for item in items {
            guard let header = TimelineRowHeader.header(of: item.content), case .named(let name) = header.senderLabel else {
                continue
            }
            names[header.sender] = name
        }
        return names
    }

    /// Measures and configures again, in place, the shown rows whose pills name one of `renamed`, people or rooms whose
    /// name the pills just learned.
    func relayRenamed(_ renamed: Set<PillName>, width: LayoutWidth, model: TimelineModel) {
        guard !renamed.isEmpty, !displayed.isEmpty else {
            return
        }
        let mentioning = Self.rows(mentioning: renamed, in: displayed)
        guard !mentioning.isEmpty else {
            return
        }
        let before = captureAnchor(model: model)
        for index in mentioning {
            rowMeasurements[displayed[index].id] = measure(of: displayed[index], width: width, key: model.key)
        }
        RowHeightChange.commit {
            table.noteHeightOfRows(withIndexesChanged: mentioning)
            reconfigure(rows: mentioning)
        }
        restore(before, keeping: .unchangedRow)
    }

    /// The positions among `items` of the messages whose pills name one of `named`.
    static func rows(mentioning named: Set<PillName>, in items: [TimelineItem]) -> IndexSet {
        IndexSet(
            items.indices.filter { index in
                TimelineTextLayout.pillNames(of: items[index].content).contains(where: named.contains)
            })
    }

    /// Applies `target` to the table in one update, keeping the reading position and the focused item.
    ///
    /// The rule every update keeps (owner 2026-11-17: on each send the app seemed to clear what it drew and draw it
    /// again): an update changes only the rows whose content changed, in place, with their typeset lines ready
    /// (`arrivingShownRows`); a row keeps its name, and so its view, across a send (the model names an own message by
    /// its transaction for life, `SourceEvent.rowName`, and an echo shares the message's cell); nothing is cleared and
    /// drawn again. A row is made anew only when it is new or its cell kind changes. `RowRedrawProbe` in the interface
    /// tests checks it frame by frame.
    func apply(_ target: [TimelineItem], context: TimelineRowContext, width: LayoutWidth, model: TimelineModel) {
        let landsAtUnread = model.needsOpeningUnreadPlacement && target.contains { $0.content == .readMarker }
        // A box send's row arriving takes the list to its end, as Slack's does, wherever the reader was.
        let sendArrives = showsBoxSend(in: target, model: model)
        let arrivals = shownNewestPageLoaded ? newArrivals(in: target) : []
        let clip = scrollView.contentView.bounds
        let priorTail = displayed.last?.id
        let advancing = followingArrival ? arrivalScroll : nil
        // Deleting or editing an earlier message can displace Reply just like a new arrival.
        // Respect the target in scrollback, without making the reader follow the live end.
        let canHold = !landsAtUnread && !sendArrives && !model.needsLatestPlacement && activityRunAnchor == nil
        let action = canHold ? reactionPickerItem ?? actionUnderPointer() : nil
        let wasFollowing = followsLiveEdge || liveActionAnchor != nil
        let held = activityRunAnchor ?? action.flatMap { id in target.contains { $0.id == id } ? id : nil }
        // The pointer may still be over Add Reaction when the first pill
        // appears. At the live end, show the result above the composer.
        let revealReaction = if let action, reactionPickerItem == nil, let old = displayed.last, let new = target.last,
            old.id == action, new.id == action {
            Self.ownReactionCount(new) > Self.ownReactionCount(old)
        } else { false }
        let rule = activityRunAnchor.map(AnchorRule.disclosure) ?? (held == nil ? .unchangedRow : .firstShown)
        activityRunAnchor = nil
        let before = captureAnchor(
            model: model, holding: held, landingAtUnread: landsAtUnread, followingHeldEnd: held == nil || revealReaction, pinning: sendArrives)
        // A saved edit's editor whose row now shows the save goes before the rows are measured: the row takes its new
        // text and its height in this update, the frame the editor leaves.
        releaseSavedInlineEdit(arriving: target)
        let renamed = renamedPending
        renamedPending = []
        applyingUpdate = true
        let plan = TableUpdatePlan(from: displayed, to: target) { before, after in
            TimelineRowMetrics.kind(of: before).reuseIdentifier != TimelineRowMetrics.kind(of: after).reuseIdentifier
        }
        let notices = Self.newNotices(from: displayed, to: target)
        shownNewestPageLoaded = model.holdsNewestRows
        // Until the model shows rows of its window (a thread card shows its root alone while they are read), the view
        // follows its last row as a new window's does.
        shownHoldsNewest = shownNewestPageLoaded || model.rows.isEmpty
        let previewChanges = reconcilePreviews(in: target, context: context)
        var nextMeasurements: [TimelineRowID: TimelineRowMeasurement] = [:]
        nextMeasurements.reserveCapacity(target.count)
        for item: TimelineItem in target {
            nextMeasurements[item.id] = measure(
                of: item, width: width, key: model.key, intro: context.intro, today: context.today, historyKeys: context.historyKeys, inserting: true)
        }
        let previousContext = rowContext
        let historyKeysMoved = Self.historyKeysRows(from: rowContext, to: context)
        let contextChanged = context != rowContext
        let dayChanged = context.today != rowContext.today
        let actionsChanged = !context.offersSameActions(as: rowContext)
        let wasEmpty = displayed.isEmpty
        let restyled = isRestyled
        rowMeasurements = nextMeasurements
        displayed = target
        if let shown = menuCardItem, !target.contains(where: { $0.id == shown }) {
            // The message the open menu belongs to left the transcript (removed, or the window moved past it).
            closeMenuCard()
        }
        heightsWidth = .width(width)
        laidOutAt = [:]
        shownStyle = environment.textLayout.style.revision
        rowContext = context
        followPeoplePhotos()
        revision &+= 1
        if wasEmpty {
            table.deferContentPreparation {
                table.insertRows(at: IndexSet(integersIn: 0..<target.count), withAnimation: [])
            }
            model.rowsShown()
        } else {
            table.beginUpdates()
            plan.apply(to: table)
            table.endUpdates()
        }
        // History keys, the conversation intro and the day (which words say when the room was created) can change the
        // height of a row whose content stayed the same.
        let introChanged = context.intro != previousContext.intro
        let introMoved = introChanged || dayChanged
        let changed = IndexSet(displayed.indices.filter { index in
            historyKeysMoved.contains(displayed[index].id) || (introMoved && Self.showsIntro(displayed[index]))
        }).union(IndexSet(plan.updates)).union(previewChanges)
        // A row's new height (a reaction, an edit, a late name) lands in this frame rather than easing in.
        RowHeightChange.commit {
            if !changed.isEmpty {
                table.noteHeightOfRows(withIndexesChanged: changed)
                table.placeRowViews(afterUpdate: true)
                reconfigure(rows: changed)
            }
            if !wasEmpty, !renamed.isEmpty {
                // A name that arrived late (a mentioned person's lookup answered): only the rows whose pills name them
                // read anew, in place, where the reader left them (owner report R14).
                let mentioning = Self.rows(mentioning: renamed, in: displayed).subtracting(changed)
                reconfigure(rows: mentioning)
                table.noteHeightOfRows(withIndexesChanged: mentioning)
            }
            if restyled {
                // Every kept row was measured and typeset in the old style: each takes its new height and lines.
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<displayed.count))
            }
        }
        if restyled {
            reconfigure(rows: IndexSet(integersIn: 0..<displayed.count))
        } else if contextChanged {
            if actionsChanged {
                followActions(from: previousContext, skipping: changed)
            }
            reconfigureGapRows()
            if !introChanged { reconfigureIntro() }
            if dayChanged {
                reconfigureDayDividers()
            }
        }
        restore(before, keeping: rule, opening: wasEmpty && !showsOpeningIndicator)
        if case .pinned = before.edge, !arrivals.isEmpty || advancing != nil, let priorTail,
           held == nil, canHold, shownHoldsNewest {
            beginArrival(after: priorTail, from: clip, advancing: advancing)
        }
        if landsAtUnread {
            model.placedUnreadOpening()
        }
        if pendingNewLine, let marker = displayed.firstIndex(where: { $0.content == .readMarker }) {
            // The bar's words moved the window to the first unread message: it opens at the New line, in this update.
            pendingNewLine = false
            jumpTracker.reachNewLine()
            scroll(toY: table.rect(ofRow: marker).minY - newLineRest)
        }
        refreshHoverBar()
        statistics.applications += 1
        if case .unpinned = before.edge, !isPinnedToLiveEdge {
            // A new reaction, edit or thread link can also grow a held row.
            // Resume following on pointer exit even if no new message arrived.
            if let action, wasFollowing { liveActionAnchor = (action, scrollView.contentView.bounds.minY) }
            if !arrivals.isEmpty { showJumpPill(adding: arrivals.count) }
        }
        if loopAlarm.applied(rows: target.map(\.id), arrived: !arrivals.isEmpty) {
            raise(.listSwapping)
            Log.ui.notice("the timeline's list swapped between two sets of rows with nothing arriving; it asks for no history until the person acts or something arrives")
        }
        announce(arrivals)
        for notice in notices {
            environment.poster.announce(notice, priority: .high, from: table)
        }
        if let pendingOriginal {
            seekOriginal(pendingOriginal, asked: .again)
        }
        if model.needsLatestPlacement && model.holdsNewestRows {
            model.placedLatest()
        }
        applyingUpdate = false
        offerLatest?(!shownHoldsNewest && !displayed.isEmpty, unseenBelow)
        applyKeyboardLanding()
        refreshOpenReactions()
        scrolled()
        if let action, reactionPickerItem == nil { checkActionAfterUpdate(action) }
        // A box send's composer clears in this update, the frame its row appears.
        model.echoesDrawn(target)
        onApplied()
    }

    private static func ownReactionCount(_ item: TimelineItem) -> Int {
        TimelineRowHeader.header(of: item.content)?.reactions.count { $0.own != .none } ?? 0
    }

    /// The words of every cancelled upload's notice that `target` shows where `shown` showed the same message on its way:
    /// the moment the user cancelled too late to stop the upload, which VoiceOver reads at once (owner 2026-11-13). A
    /// notice already shown, or one found when the room opens, is not read again.
    package static func newNotices(from shown: [TimelineItem], to target: [TimelineItem]) -> [String] {
        // Avoid copying every message into a second dictionary on each update.
        let notices = target.filter { item in
            if case .outgoing(let echo) = item.content, case .notice = SendingState(echo) { return true }
            return false
        }
        guard !notices.isEmpty else { return [] }
        let before = Dictionary(shown.indices.map { (shown[$0].id, $0) }) { first, _ in first }
        return notices.compactMap { item in
            guard let index = before[item.id], case .outgoing(let was) = shown[index].content
            else {
                return nil
            }
            if case .notice = SendingState(was) {
                return nil
            }
            return TimelineRowDescription.failureLineLabel(of: item)
        }
    }

    /// Applies a changed history state or freshness to the gap rows only, and changed capabilities (the account's or the
    /// room's power rules) to every row, since they decide each row's actions: its menu, hover bar and VoiceOver actions.
    func refreshContext(_ context: TimelineRowContext) {
        guard context != rowContext else {
            return
        }
        let actionsChanged = !context.offersSameActions(as: rowContext)
        let dayChanged = context.today != rowContext.today
        let liveChanged = [rowContext.liveCall, context.liveCall].compactMap(\.self)
        let introChanged = context.intro != rowContext.intro
        let rulesArrived = !rowContext.room.rulesRead && context.room.rulesRead
        let previousContext = rowContext
        let historyKeysMoved = Self.historyKeysRows(from: rowContext, to: context)
        rowContext = context
        let previewChanges = reconcilePreviews(in: displayed, context: context)
        // A new day can change the words that say when the room was created, and so the intro's lines.
        let changed = IndexSet(displayed.indices.filter { index in
            historyKeysMoved.contains(displayed[index].id) || (dayChanged && Self.showsIntro(displayed[index]))
        }).union(previewChanges)
        if !changed.isEmpty, let width = layoutWidth, let model {
            // History, allowed previews or the day changed. Install the new bands before restoring the reading place.
            let before = captureAnchor(model: model)
            for index in changed {
                rowMeasurements[displayed[index].id] = measure(of: displayed[index], width: width, key: model.key)
            }
            RowHeightChange.commit {
                table.noteHeightOfRows(withIndexesChanged: changed)
                table.placeRowViews(afterUpdate: true)
                reconfigure(rows: changed)
            }
            restore(before, keeping: .unchangedRow)
        }
        followPreviews()
        if introChanged {
            followPeoplePhotos()
        }
        if actionsChanged {
            followActions(from: previousContext)
        }
        reconfigureGapRows()
        reconfigureIntro()
        if dayChanged {
            reconfigureDayDividers()
        }
        if !liveChanged.isEmpty {
            // The call row that starts or stops being live redraws its tint and badge; its height stays.
            reconfigure(rows: IndexSet(displayed.indices.filter { liveChanged.contains(displayed[$0].id) }))
        }
        // The bar already showing follows the new rules: a reaction the room no longer allows goes from it.
        refreshHoverBar()
        if rulesArrived {
            menuGainsWhatTheRulesAllow()
        }
    }

    /// What the rows offer changed (the room's rules read after the rows, the account's capabilities, forwarding): each
    /// loaded row takes the new context without being configured, laid out or drawn again, except a row whose drawing
    /// follows what it offers (`TimelineRowView.drawsWhatItOffers`), which is configured, and the rows in `skipping`,
    /// configured by the update already. The owner's report of rows drawn again for no reason he could see (2026-11-17):
    /// opening a conversation configured every visible row a second time when the room's rules arrived.
    func followActions(from previous: TimelineRowContext, skipping: IndexSet = IndexSet()) {
        table.enumerateAvailableRowViews { view, index in
            guard !skipping.contains(index), let row = view as? TimelineRowView, let shown = row.configuration else { return }
            // A permission change updates controls. The loaded row still owns
            // its text even if preparing other conversations evicted the cache.
            if TimelineRowView.drawsWhatItOffers(shown.item, changedFrom: previous, to: rowContext) {
                row.configure(shown.with(context: rowContext))
            } else {
                row.take(rowContext)
            }
        }
        statistics.contextsTaken += 1
    }

    /// Midnight changes day dividers and the dates beside older thread messages.
    /// Update the loaded rows in place, without changing the reader's position.
    func reconfigureDayDividers() {
        if case .thread = rowContext.thread {
            table.enumerateAvailableRowViews { view, _ in
                guard let row = view as? TimelineRowView, let shown = row.configuration else { return }
                row.configure(shown.with(context: rowContext))
            }
        } else {
            reconfigure(rows: IndexSet(dayRows))
        }
        // The pinned date is outside the table and midnight need not cause a scroll.
        placeStickyDate()
    }

    /// Reconfigures the conversation intro at the top of history, whose facts may have changed (DESIGN 3.8.1): its height
    /// is fixed, so nothing is laid out again.
    func reconfigureIntro() {
        reconfigure(rows: IndexSet(displayed.indices.filter { displayed[$0].content == .boundary(.roomStart) }))
    }

    /// Runs `change` as one anchored update of the shown model's rows. The live edge, reading anchor and focus stay
    /// with the same transcript. `held` takes precedence as the anchor when its row is visible.
    package func keepingReadingPlace(of model: TimelineModel?, holding held: TimelineRowID? = nil, _ change: () -> Void) {
        guard let model else {
            change()
            return
        }
        let before = captureAnchor(model: model, holding: held)
        change()
        if self.model === model { restore(before) }
    }

    /// Applies the heights of `rows`, whose drawing follows something that changed (the intro's facts, the account's
    /// remedies), in one anchored update, and configures them again; no other row is touched.
    func refreshHeights(of rows: IndexSet, width: LayoutWidth, model: TimelineModel) {
        guard !rows.isEmpty else {
            return
        }
        let before = captureAnchor(model: model)
        for index in rows {
            rowMeasurements[displayed[index].id] = measure(of: displayed[index], width: width, key: model.key)
        }
        RowHeightChange.commit {
            table.noteHeightOfRows(withIndexesChanged: rows)
            reconfigure(rows: rows)
        }
        restore(before)
    }

    /// Whether `item`'s row is the conversation's intro, whose drawing and height follow the intro's facts.
    static func showsIntro(_ item: TimelineItem) -> Bool {
        item.content == .boundary(.roomStart)
    }

    /// Whether `item`'s row says a remedy for an unreadable message (`UndecryptableText.sentence(of:remedies:)`).
    static func followsRemedies(_ item: TimelineItem) -> Bool {
        if case .undecryptable = item.content { true } else { false }
    }

    /// Applies heights measured at a new width or in a new text style to every row in one anchored update.
    func refreshHeights(width: LayoutWidth, model: TimelineModel) {
        let held = measurementsNeedWidth(width) ? threadRowForWidthChange : nil
        let before = captureAnchor(model: model, holding: held, followingHeldEnd: false, heldEdge: openThreadAnchor.edge)
        var resized = IndexSet()
        for (index, item) in displayed.enumerated() {
            let measured = measure(of: item, width: width, key: model.key)
            if measured.height != rowMeasurements[item.id]?.height { resized.insert(index) }
            rowMeasurements[item.id] = measured
        }
        heightsWidth = .width(width)
        laidOutAt = [:]
        shownStyle = environment.textLayout.style.revision
        RowHeightChange.commit {
            if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
            reconfigure(rows: IndexSet(loadedRowViews().keys))
        }
        restore(before)
        viewportChanged()
    }

    /// The width changed: every visible or retained row view is laid out at the column's width in this frame, and
    /// drawn again in an anchored update, so the row being read keeps its top (the list its end) at every frame of a live
    /// resize and in a change of one step (the thread panel opening or closing, the list pane, zoom, full screen); then,
    /// outside a live resize and at its end, every row is measured off-main and applied in one anchored update. While a
    /// thread is open beside the conversation, or closing, the message whose thread it is keeps its top when it is on
    /// screen: the panel opening or closing moved it by however much the rows above it changed height, since the first
    /// row on screen was the one held (the owner's report of 2026-11-17; Slack's conversation keeps the message whose
    /// thread opened where it was). Measuring the height alone left each row drawing the lines of the width the resize started from, its
    /// reactions placed for the new height: they lay over the words or apart from them, and the words ran past the
    /// column, until the resize ended (the owner's report of 2026-11-17).
    ///
    /// The rows are laid out to a fixed point: a pass takes visible and retained rows not laid out at this width yet, the
    /// place is restored, and the next pass takes the rows the restored place brought on screen (widening at the list's
    /// end shrinks the rows on screen and shows older rows above them), until a pass finds none. It ends: every pass
    /// lays out at least one row no pass laid out at this width, and a row once laid out at the width is not taken
    /// again, so there are at most as many passes as rows (`displayed.count`), and in practice as many as the rows the
    /// pane can show one after another (tests count the passes against the rows on screen). What one call lays out is
    /// the rows visible or retained at the start of one of its passes, each once (`statistics.widthRowsLaidOut`): not the rows on
    /// screen before and after it, since a row a pass reveals at the top can be pushed off again by the row under it
    /// growing in the next pass. Each row is typeset once per width: a width the row was typeset at earlier in the resize
    /// is taken from the cache, and a call at a width already laid out (a frame that changed only the height, a second
    /// layout pass) does nothing.
    func widthMayHaveChanged() {
        statistics.widthPasses = 0
        statistics.widthRowsLaidOut = 0
        guard let model, let width = layoutWidth, !displayed.isEmpty, measurementsNeedWidth(width) else {
            return
        }
        if !isInLiveResize {
            requestFrame()
        }
        layOutRowsOnScreen(at: width, model: model, holding: threadRowForWidthChange, heldEdge: openThreadAnchor.edge)
    }

    /// Both width passes need the same edge. When opening an earlier thread at the bottom of the
    /// conversation, let newer messages rewrap below the clicked row. Keep following the bottom
    /// for a live resize or when the thread itself ends the conversation.
    private var threadRowForWidthChange: TimelineRowID? {
        guard let openThreadRoot else { return nil }
        let row = TimelineRowID.item(.event(openThreadRoot))
        if followsLiveEdge, isInLiveResize || displayed.last?.id == row { return nil }
        return row
    }

    /// A live width pass can replace individual rows while the last complete measurement still reports the old width.
    func measurementsNeedWidth(_ width: LayoutWidth) -> Bool {
        heightsWidth != .width(width) || laidOutAt.values.contains { $0 != width }
    }

    /// Whether the conversation is being resized live: its view says so (a split view's divider dragged), or its root
    /// view was told a live resize started (the window's edge dragged; `TimelineResizeHost.liveResizing`).
    var isInLiveResize: Bool {
        view.inLiveResize || (view as? TimelineResizeHost)?.liveResizing == true
    }

    /// Lays out the exposed and retained rows at `width` to a fixed point, keeping one anchor through every pass.
    func layOutRowsOnScreen(at width: LayoutWidth, model: TimelineModel, holding held: TimelineRowID? = nil, heldEdge: RowEdge = .top) {
        var anchor: AnchorCapture?
        var passes = 0
        var laidOut = 0
        table.deferContentPreparation {
            RowHeightChange.commit {
                while passes <= displayed.count {
                    let visible = table.rows(in: scrollView.contentView.documentVisibleRect)
                    let candidates = IndexSet(integersIn: visible.lowerBound..<visible.upperBound).union(IndexSet(loadedRowViews().keys))
                    let rows = IndexSet(candidates.filter { displayed.indices.contains($0) && laidOutAt[displayed[$0].id] != width })
                    guard !rows.isEmpty else { break }
                    passes += 1
                    laidOut += rows.count
                    let before = anchor ?? captureAnchor(model: model, holding: held, followingHeldEnd: held == nil, heldEdge: heldEdge)
                    let (changed, resized, prepared) = typesetNow(rows, width: width, model: model)
                    if !resized.isEmpty {
                        anchor = before
                        table.noteHeightOfRows(withIndexesChanged: resized)
                    }
                    for index in changed {
                        guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else { continue }
                        let item = displayed[index]
                        if let measurement = rowMeasurements[item.id],
                            view.reflow(item, prepared: prepared[index], measurement: measurement, columnWidth: CGFloat(width.points)) {
                            continue
                        }
                        if let configuration = configuration(at: index) {
                            view.configure(configuration)
                            showJump(in: view, item: item)
                        }
                    }
                    // Move the reading anchor to discover the next rows without building views at intermediate offsets.
                    if !resized.isEmpty { place(before, keeping: .firstShown) }
                }
            }
        }
        if anchor != nil {
            prepareVisibleRows()
        } else if laidOut > 0 {
            table.layoutSubtreeIfNeeded()
        }
        statistics.widthPasses = passes
        statistics.widthRowsLaidOut = laidOut
        if let anchor {
            repostFocus(previousView: anchor.focusedView)
        }
    }

    /// Lays `rows` out at `width` now (typeset, or taken from the typesetter's cache at that width) and records their
    /// heights and the width. Only rows whose height actually changed need the table to update its geometry.
    private func typesetNow(_ rows: IndexSet, width: LayoutWidth, model: TimelineModel) -> (changed: IndexSet, resized: IndexSet, prepared: [Int: PreparedText]) {
        var changed = IndexSet()
        var resized = IndexSet()
        var prepared: [Int: PreparedText] = [:]
        for index in rows where displayed.indices.contains(index) {
            let item = displayed[index]
            laidOutAt[item.id] = width
            guard inlineEdit?.item != item.id else {
                continue
            }
            let previous = rowMeasurements[item.id]
            let measured: TimelineRowMeasurement
            if let row = environment.textLayout.textRow(for: item, width: width) {
                let text = environment.textLayout.prepareTextNow(row, in: model.key)
                prepared[index] = text
                measured = measure(of: item, width: width, key: model.key, preparedHeight: text.measurement.height)
            } else {
                // A row without typeset text follows the column too (a picture's tile, the intro's words, a card), so it
                // takes its height at the width in this frame, where the off-main pass would find it and move the list.
                measured = measure(of: item, width: width, key: model.key)
                guard Self.followsWidthWithoutText(item) || measured != previous else { continue }
            }
            rowMeasurements[item.id] = measured
            changed.insert(index)
            if measured.height != previous?.height { resized.insert(index) }
        }
        return (changed, resized, prepared)
    }

    /// Whether `item`'s row has no text to measure and still changes height with the column: a picture or a video, whose
    /// tile is fitted to the column, an echo of one sent without words, and the intro, whose sentence wraps in it.
    static func followsWidthWithoutText(_ item: TimelineItem) -> Bool {
        switch TimelineRowMetrics.kind(of: item) {
        case .media, .echo, .intro: true
        case .message, .file, .notice, .poll, .roomChange, .compact, .gap, .daySeparator, .readMarker: false
        }
    }

    /// Whether an update keeps the viewport at the last row: the viewport's bottom is at it and the shown window holds the
    /// newest rows (the live end, a thread's newest reply). A window of older history (around a linked message, or a piece of history shorter than the
    /// viewport) is not followed to its last row: what it gains below the reader, a gap's history included, arrives
    /// below without moving what they read off screen.
    var followsLiveEdge: Bool {
        (isPinnedToLiveEdge || followingArrival) && shownHoldsNewest
    }

    /// Any other scroll, including a scrollbar drag or keyboard jump, takes priority.
    var followingArrival: Bool {
        guard let arrivalScroll else { return false }
        return abs(scrollView.contentView.bounds.minY - arrivalScroll.position) <= 0.5
    }

    private func beginArrival(after tail: TimelineRowID, from clip: CGRect, advancing: ArrivalScroll?) {
        guard let row = index(of: tail), attention == .reported, replyJumpScroll == nil, !isLiveScrolling, !isInLiveResize,
              menuItem == nil, !selectionDragging,
              environment.options.options.motion != .reduced, !environment.announcer.screenReaderRunning else { return }
        let prior = table.rect(ofRow: row).maxY - clip.height - (advancing.map { $0.end - clip.minY } ?? 0)
        let end = scrollView.contentView.bounds.minY
        guard prior >= 0, end - prior > 2, end - prior <= min(142, clip.height / 3) else { return }
        // Don't parade a toolbar over every message crossing a resting pointer.
        if advancing == nil, let point = pointerReport?.point {
            pauseReadingHover()
            if pointerOver == nil { displacedActionPoint = point }
        }
        let motion = ArrivalScroll(
            end: end, position: prior, velocity: advancing?.velocity ?? 0,
            updated: advancing?.updated ?? environment.clock.now(), tick: advancing?.tick)
        placeArrival(motion)
    }

    /// A wheel or scrollbar can take over before the last message is legible.
    /// Count only the portion below the old viewport, before the user's scroll.
    func interruptArrival() {
        guard let motion = arrivalScroll else { return }
        arrivalScroll = nil
        let clip = scrollView.contentView.bounds
        let visible = max(motion.position, clip.minY)
        let hidden = motion.end - visible
        guard hidden > Self.liveEdgeSlack else { return }
        // The unread banner may have changed the height of the clip in the meantime.
        let below = CGRect(x: 0, y: table.rowsHeight - hidden + Self.liveEdgeSlack, width: clip.width, height: hidden - Self.liveEdgeSlack)
        let count = rowFrames(in: below).count { Self.incomingMessage($0.item) }
        if count > 0 { showJumpPill(adding: count) }
    }

    func advanceArrival(on tick: FrameTick) {
        guard var motion = arrivalScroll else { return }
        guard replyJumpScroll == nil, followingArrival, !isLiveScrolling, !selectionDragging, menuItem == nil else {
            interruptArrival()
            return
        }
        // Reaching a button mid-scroll should offer the same stable target as a
        // pointer already over it when the message arrived.
        if let target = reactionPickerItem ?? actionUnderPointer() {
            interruptArrival()
            liveActionAnchor = (target, scrollView.contentView.bounds.minY)
            return
        }
        guard motion.tick != tick else {
            environment.scheduler.requestFrame(for: self)
            return
        }
        motion.tick = tick
        motion.advance(to: environment.clock.now())
        if motion.end - motion.position < 0.5 || environment.options.options.motion == .reduced {
            scrollToLiveEdge()
        } else {
            placeArrival(motion)
        }
    }

    private func placeArrival(_ motion: ArrivalScroll) {
        let clip = scrollView.contentView
        arrivalScroll = motion
        let y = motion.position
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
        environment.scheduler.requestFrame(for: self)
    }

    /// Whether the viewport's bottom is within 2 pt of the last row.
    var isPinnedToLiveEdge: Bool {
        let visible = scrollView.contentView.documentVisibleRect
        if visible.maxY >= table.rowsHeight - Self.liveEdgeSlack { return true }
        guard let intro = compactIntroLimit else { return false }
        return abs(visible.minY - intro) <= Self.liveEdgeSlack
    }

    /// An introduction can be the automatic landing with room activity
    /// below it. Scrolling to those events chooses the actual end instead.
    var readingPastIntro: Bool {
        guard let limit = compactIntroLimit else { return false }
        return scrollView.contentView.bounds.minY > limit + Self.liveEdgeSlack
    }

    /// Scrolls to the last row, using the measured rows even while AppKit is resizing the table.
    func scrollToLiveEdge(keepingLastRow: Bool = false) {
        arrivalScroll = nil
        let clip = scrollView.contentView
        let end = max(table.rowsHeight - clip.bounds.height, -topInset)
        let y = keepingLastRow ? end : min(end, compactIntroLimit ?? end)
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// In an empty room, keep the introduction's heading in view even if its activity events push it past the header.
    private var compactIntroLimit: CGFloat? {
        guard displayed.count <= 12, Self.messageRowCount(of: displayed) == 0,
              case .known(let intro) = rowContext.intro, !intro.isOneToOne, intro.invitation == nil,
              let index = displayed.firstIndex(where: Self.showsIntro) else { return nil }
        let width = layoutWidth.map { CGFloat($0.points) } ?? .greatestFiniteMagnitude
        return table.rect(ofRow: index).minY + RoomIntroTokens.top(at: width) - RoomIntroTokens.visibleTop
    }

    /// Leave two lines of context beyond the sticky date so a sentence cut by the edge of
    /// one page is readable in full on the next. Use the same stride in either direction.
    package func scrollPage(_ direction: ReadingDirection) -> Bool {
        guard let model, isViewLoaded, !view.isHiddenOrHasHiddenAncestor else {
            return false
        }
        let viewport = scrollView.contentView.bounds
        guard viewport.height > 0 else {
            return false
        }
        replyJumpScroll = nil
        model.keepOpeningPosition()
        let context = stickyDate.metrics.dividerHeight + 3 * previewScale.bodyPointSize
        let stride = viewport.height - min(context, (viewport.height / 3).rounded(.down))
        scroll(toY: viewport.minY + (direction == .up ? -stride : stride))
        if scrollView.contentView.bounds.minY != viewport.minY {
            showScrollerForPerson()
            pausePointerHoverWhileScrolling()
        }
        return true
    }

    /// Scrolls so `row`'s top meets the viewport's top, as near as the rows allow, and reports the new viewport; false
    /// while the table does not show the row. Later updates keep it where it is, as they keep any reading position.
    package func scrollToTop(of row: TimelineRowID) -> Bool {
        guard let index = index(of: row) else {
            return false
        }
        model?.keepOpeningPosition()
        scroll(toY: table.rect(ofRow: index).minY)
        viewportChanged()
        return true
    }

    /// Whether the table shows `row` with its top, the header line that holds its sender and send state, in the
    /// viewport.
    package func showsTop(of row: TimelineRowID) -> Bool {
        guard let index = index(of: row) else {
            return false
        }
        let top = table.rect(ofRow: index).minY
        let visible = scrollView.contentView.documentVisibleRect
        return top >= visible.minY - 0.5 && top < visible.maxY
    }

    /// The row views the table holds now, by row index: which row kept its view from one update to the next.
    package func loadedRowViews() -> [Int: TimelineRowView] {
        var views: [Int: TimelineRowView] = [:]
        table.enumerateAvailableRowViews { view, index in
            if let row = view as? TimelineRowView {
                views[index] = row
            }
        }
        return views
    }

    /// How far the top of `row` lies below the viewport's top (negative above it); nil when the list does not hold it.
    package func topOffset(of row: TimelineRowID) -> Double? {
        guard let index = index(of: row) else {
            return nil
        }
        return Double(table.rect(ofRow: index).minY - scrollView.contentView.documentVisibleRect.minY)
    }

    /// Records what the user reads before an update: the live-edge pin, the visible rows with their offsets from the
    /// viewport's top (fully visible ones first), and the focused row's view.
    private func captureAnchor(
        model: TimelineModel, holding held: TimelineRowID? = nil, landingAtUnread: Bool = false, followingHeldEnd: Bool = true,
        heldEdge: RowEdge = .top, pinning: Bool = false
    ) -> AnchorCapture {
        if !landingAtUnread, displayed.isEmpty, let kept = keptReading, kept.model == ObjectIdentifier(model) {
            // The same timeline shown again after a restyle, or a place Back returns to, opens where the user was reading,
            // not at its anchor again. The place is kept until an update shows rows: a frame before the store answered
            // shows none (its heights refreshed for the new conversation's intro), and spending the place there left
            // the rows to open centred on the message instead, Back landing beside the place (2026-11-18). The first
            // update of rows holds `displayed`, so the next capture lets the place go.
            return AnchorCapture(
                edge: kept.pinned ? .pinned : .unpinned, anchors: kept.anchors.map { ReadingAnchor(row: $0.row, offset: $0.offset, isGap: $0.isGap) },
                focusedView: nil)
        }
        keptReading = nil
        let visible = scrollView.contentView.documentVisibleRect
        let focusedView = focus.row.flatMap(index(of:)).flatMap { table.rowView(atRow: $0, makeIfNecessary: false) }
        let edge: LiveEdgePin =
            if landingAtUnread {
                .newLine
            } else if displayed.isEmpty {
                switch model.anchor {
                case .liveEnd, .before, .after, .threadBefore, .threadAfter: .pinned
                case .around(let event): .centering(event)
                case .readPosition: .newLine
                }
            } else if (model.needsLatestPlacement || pinning) && model.holdsNewestRows {
                // A jump or send from history should land on the newest message.
                .pinned
            } else if followsLiveEdge {
                readingPastIntro ? .lastActivity : .pinned
            } else {
                .unpinned
            }
        let range = table.rows(in: visible)
        let candidates = (range.lowerBound..<range.upperBound).compactMap { index -> ReadingAnchor? in
            guard displayed.indices.contains(index) else {
                return nil
            }
            return ReadingAnchor(
                row: displayed[index].id, offset: table.rect(ofRow: index).minY - scrollView.contentView.bounds.minY, isGap: Self.isGap(displayed[index]),
                height: table.rect(ofRow: index).height,
                successor: displayed.indices.contains(index + 1) ? .row(displayed[index + 1].id) : .last)
        }
        // A gap row is the last resort: the rows its history brings arrive next to it, so holding it in place would push
        // the message the reader reads away and keep the gap on screen.
        let read = candidates.filter { !$0.isGap }
        let anchors = read.filter { $0.offset >= 0 } + read.filter { $0.offset < 0 } + candidates.filter(\.isGap)
        if let index = held.flatMap(index(of:)), var anchor = anchors.first(where: { $0.row == displayed[index].id }) {
            // If messages follow the thread's root, they can grow below it as the pane narrows. Holding the bottom
            // would then move the root or scroll it out of view. A root at the end can still follow the bottom, except
            // for the thread panel, whose held edge is the one the person acted on (`openThreadAnchor`).
            if heldEdge == .bottom {
                anchor.offset = table.rect(ofRow: index).maxY - scrollView.contentView.bounds.minY
                anchor.edge = .bottom
            }
            let pin: LiveEdgePin = followingHeldEnd && (anchor.row == displayed.last?.id || model.needsLatestPlacement) ? edge : .unpinned
            return AnchorCapture(edge: pin, anchors: [anchor] + anchors.filter { $0.row != anchor.row }, focusedView: focusedView)
        }
        return AnchorCapture(edge: edge, anchors: anchors, focusedView: focusedView)
    }

    /// Keeps where the user reads `model` now, so the next time the timeline shows it from nothing (`hide()` then
    /// `show(_:history:)`, as a change of appearance or text size does) it opens there rather than at its anchor again:
    /// pinned to the newest message if it was, else the first visible row at its offset. A light and a dark window of
    /// the same conversation show the same rows in the same places.
    package func keepReadingPlace(of model: TimelineModel) {
        guard !displayed.isEmpty else {
            return
        }
        let visible = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: visible)
        let anchors = (range.lowerBound..<range.upperBound).compactMap { index -> KeptReading.Anchor? in
            guard displayed.indices.contains(index) else {
                return nil
            }
            return KeptReading.Anchor(row: displayed[index].id, offset: table.rect(ofRow: index).minY - scrollView.contentView.bounds.minY, isGap: Self.isGap(displayed[index]))
        }
        let read = anchors.filter { !$0.isGap }
        keptReading = KeptReading(
            model: ObjectIdentifier(model), pinned: followsLiveEdge,
            anchors: read.filter { $0.offset >= 0 } + read.filter { $0.offset < 0 } + anchors.filter(\.isGap))
    }

    /// Scrolls so the first anchor still shown keeps its offset (or stays pinned, or centres a focused event), in the
    /// same run-loop pass as the update, and re-posts focus. A derived row whose identity the update changed (a day
    /// separator whose first event moved when older rows of its day arrived) is skipped for the next visible row.
    ///
    /// An update of the rows (`keeping: .unchangedRow`) also skips a row whose height the update changed, for the first
    /// visible row that kept its height: older messages of the same sender arriving above the first message under a day
    /// line take that message into their run, and it loses its sender line; held by its top, every row under it moved up
    /// by the line's height each time older messages loaded while the person read at the top of the list (2026-11-17).
    /// When every visible row changed height, the first one still shown keeps its offset as before.
    private func restore(
        _ before: AnchorCapture, keeping rule: AnchorRule = .firstShown, restoringFocus: Bool = true, opening: Bool = false
    ) {
        if opening {
            table.deferContentPreparation {
                place(before, keeping: rule)
            }
        } else {
            place(before, keeping: rule)
        }
        prepareVisibleRows()
        if restoringFocus {
            repostFocus(previousView: before.focusedView)
        }
    }

    /// Moves the viewport to its anchor before preparing or focusing any of its row views.
    private func place(_ before: AnchorCapture, keeping rule: AnchorRule) {
        let pressed = pressedEdge
        pressedEdge = nil
        switch before.edge {
        case .pinned:
            scrollToLiveEdge()
        case .lastActivity:
            scrollToLiveEdge(keepingLastRow: true)
        case .centering(let event):
            if let index = index(of: .item(.event(event))) ?? displayed.firstIndex(where: { Self.shows(event, $0) }) {
                scroll(toY: messageLandingOrigin(row: index))
            } else {
                scrollToLiveEdge()
            }
        case .newLine:
            if let marker = displayed.firstIndex(where: { $0.content == .readMarker }) {
                scroll(toY: table.rect(ofRow: marker).minY - newLineRest)
            } else {
                scrollToLiveEdge()
            }
        case .unpinned:
            let shown = before.anchors.compactMap { anchor in
                (index(of: anchor.row) ?? renamedRun(of: anchor)).map { (anchor: anchor, index: $0) }
            }
            let kept =
                switch rule {
                case .firstShown, .disclosure: shown.first
                case .unchangedRow:
                    shown.first { shown in shown.anchor.height.map { abs(table.rect(ofRow: shown.index).height - $0) < 0.5 } ?? true } ?? shown.first
                }
            if let kept {
                let rect = table.rect(ofRow: kept.index)
                var y = (kept.anchor.edge == .bottom ? rect.maxY : rect.minY) - kept.anchor.offset
                // Show the newly disclosed events without scrolling their Hide button under the date.
                // If they fit already, the pressed control stays exactly where it was.
                if case .disclosure(let id) = rule, kept.anchor.row == id,
                    case .collapsedRun(let run) = displayed[kept.index].content, run.expanded,
                    let last = run.rows.last.flatMap({ index(of: $0.id) })
                {
                    let height = scrollView.contentView.bounds.height
                    let clearance = min(height / 3, max(newLineRest, stickyDate.metrics.dividerHeight + 8))
                    y = max(y, min(table.rect(ofRow: last).maxY - height, rect.minY - clearance))
                }
                scroll(toY: y)
            } else if let pressed {
                // There was no visible overlap within the retained rows. Show the end nearest the previous window.
                switch pressed {
                case .older: scrollToLiveEdge()
                case .newer: scroll(toY: 0)
                }
            }
        }
    }

    /// Gives the rows the reader sees their views in the same turn as the restore that put them back on screen. While an
    /// update grows the rows above the reader (the conversation narrowing as a thread opens rewraps them), the clip
    /// still stands at its old offset and shows those older rows; if the table prepares its content then, it keeps
    /// views for them alone, and the restore scrolls back to rows that have none until a later pass prepares them again.
    /// A frame in between showed the thread's message missing with the rows under it (row B45, 2026-11-22).
    private func prepareVisibleRows() {
        let visible = scrollView.contentView.documentVisibleRect
        guard !visible.isEmpty else {
            return
        }
        table.prepareContent(in: visible)
        table.layoutSubtreeIfNeeded()
    }

    /// The position of the folded line that `anchor`, a folded line the update renamed, became: a folded line is named by
    /// its first change, so a window that grew older through it renames it. It is the folded line now followed by the
    /// row that followed it, or the last row when it was the last; nil for any other row, or when there is none.
    private func renamedRun(of anchor: ReadingAnchor) -> Int? {
        guard case .collapsed = anchor.row else {
            return nil
        }
        let candidate: Int? =
            switch anchor.successor {
            case .unknown: nil
            case .last: displayed.indices.last
            case .row(let next): index(of: next).map { $0 - 1 }
            }
        guard let candidate, displayed.indices.contains(candidate), case .collapsedRun = displayed[candidate].content else {
            return nil
        }
        return candidate
    }

    static func isGap(_ item: TimelineItem) -> Bool {
        if case .gap = item.content { true } else { false }
    }

    /// Centres the message a jump to date landed on, once, as soon as its row shows, even when it was already shown.
    func centreDateLanding(of model: TimelineModel) {
        guard let landing = model.dateLanding else { return }
        let key = ObjectIdentifier(model)
        guard centredDateLanding.map({ $0.model != key || $0.number != landing.number }) ?? true,
            let index = displayed.firstIndex(where: { Self.shows(landing.event, $0) })
        else { return }
        centredDateLanding = (key, landing.number)
        scroll(toY: messageLandingOrigin(row: index))
    }

    /// Scrolls the clip view to `y`, clamped to the document.
    func scroll(toY y: CGFloat) {
        let clip = scrollView.contentView
        let maximum = max(table.bounds.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: min(max(y, 0), maximum)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Gives focus back to the focused item's new row view when the update replaced its view, and posts
    /// `focusedUIElementChanged` for it (attack R1-P16); a focused item that left the window loses focus.
    private func repostFocus(previousView: NSTableRowView?) {
        guard let row = focus.row else {
            return
        }
        guard let index = index(of: row) else {
            focus = .none
            return
        }
        guard let current = table.rowView(atRow: index, makeIfNecessary: true), current !== previousView else {
            return
        }
        switch focus {
        case .keyboard:
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        case .accessibility:
            current.setAccessibilityFocused(true)
        case .none:
            return
        }
        environment.poster.post(.focusedUIElementChanged, for: (current as? TimelineRowView)?.messageElement ?? current)
        statistics.focusReposts += 1
    }

    /// Reconfigures the views of `rows` in place, keeping each view (and any focus on it).
    func reconfigure(rows: IndexSet) {
        for index in rows {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, let configuration = configuration(at: index) else {
                continue
            }
            view.configure(configuration)
            showJump(in: view, item: configuration.item)
        }
    }

    /// Reconfigures the gap rows that are loaded, after the history state or freshness changed.
    private func reconfigureGapRows() {
        var gaps = IndexSet()
        for (index, item) in displayed.enumerated() {
            if case .gap = item.content {
                gaps.insert(index)
            }
        }
        reconfigure(rows: gaps)
    }

    /// The position of `row` among the shown rows.
    func index(of row: TimelineRowID) -> Int? {
        TimelineItem.index(ofRow: row, in: displayed)
    }

    /// Messages from other people that the update appends after every row shown before (for announcements and the
    /// pill).
    private func newArrivals(in target: [TimelineItem]) -> [TimelineItem] {
        guard !displayed.isEmpty else {
            return []
        }
        let kept = Set(displayed.map(\.id))
        // A receipt arriving with new messages can move the same New line past some of them. A retained row
        // other than the New line locates the start of the new arrivals.
        guard let lastKept = target.lastIndex(where: { $0.id != .readMarker && kept.contains($0.id) }) else {
            return []
        }
        return target[(lastKept + 1)...].filter { Self.incomingMessage($0) }
    }

    private static func incomingMessage(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .message(let message): message.header.authorship == .others
        case .media(let media): media.header.authorship == .others
        default: false
        }
    }
}

/// A critically damped scroll. A second message extends the destination
/// without restarting the motion or moving the existing text backwards.
struct ArrivalScroll {
    let end: CGFloat
    var position: CGFloat
    var velocity: CGFloat
    var updated: ContinuousClock.Instant
    var tick: FrameTick?

    mutating func advance(to now: ContinuousClock.Instant) {
        let elapsed = updated.duration(to: now) / MotionToken.standard.duration
        updated = now
        // A little over 90% of the travel in 125 ms, with a short, gradual stop.
        let rate: CGFloat = 8
        let distance = end - position
        let slope = rate * distance - velocity
        let decay = exp(-rate * elapsed)
        position = min(end, end - (distance + slope * elapsed) * decay)
        velocity = (velocity + rate * slope * elapsed) * decay
    }
}

/// What an update must keep: the live-edge pin, the reading anchor and the focused row's view.
nonisolated private struct AnchorCapture {
    /// Whether the view was pinned to the live edge.
    let edge: LiveEdgePin
    /// The visible rows with their offsets from the viewport's top, fully visible ones first.
    let anchors: [ReadingAnchor]
    /// The focused row's view before the update.
    let focusedView: NSTableRowView?
}

/// Whether the viewport follows the live edge.
nonisolated private enum LiveEdgePin {
    /// Follows the usual landing, including a new room's setup.
    case pinned
    /// The reader chose the activity below the setup cards.
    case lastActivity
    /// Elsewhere: the reading anchor keeps its offset.
    case unpinned
    /// A first display around an event: the event is centred.
    case centering(EventId)
    /// A first display from the read position (R10): the New line at the viewport's top, so the first unread message is
    /// the first one read; the newest rows, as at the live end, when the window holds no New line.
    case newLine
}

/// Where the user read a timeline before it was shown again from nothing (`keepReadingPlace(of:)`).
nonisolated struct KeptReading {
    /// A row and its offset from the viewport's top.
    struct Anchor {
        let row: TimelineRowID
        let offset: CGFloat
        /// Whether it is a gap row, which anchors only when no other row is visible.
        let isGap: Bool
    }

    /// The model it was read in.
    let model: ObjectIdentifier
    /// Whether the view followed the live edge.
    let pinned: Bool
    /// The visible rows, fully visible ones first.
    let anchors: [Anchor]
}

/// Which shown row an update keeps in place (`restore(_:keeping:)`).
nonisolated private enum AnchorRule {
    /// The first anchor still shown.
    case firstShown
    /// The user toggled this summary. An expansion can need more room below it.
    case disclosure(TimelineRowID)
    /// The first anchor still shown whose height the update left alone, else the first still shown.
    case unchangedRow
}

/// A row the user reads, with its offset from the viewport's top (negative when it starts above).
nonisolated private struct ReadingAnchor {
    let row: TimelineRowID
    /// Its offset: where its `edge` stands below the viewport's top.
    var offset: CGFloat
    /// Which edge of the row the offset holds: its top, or its bottom (where a thread root's replies line is).
    var edge: RowEdge = .top
    /// Whether it is a gap row, which anchors only when no other row is visible.
    let isGap: Bool
    /// Its height before the update; nil when not measured (a reading place kept from an earlier showing).
    var height: CGFloat? = nil
    /// The row after it before the update, which finds a folded line the update renamed.
    var successor: AnchorSuccessor = .unknown
}

/// The row that followed an anchor before an update.
nonisolated private enum AnchorSuccessor {
    /// Not recorded.
    case unknown
    /// None: the anchor was the last row.
    case last
    case row(TimelineRowID)
}

/// Where a person was reading a conversation, kept by Go › Back's history (DESIGN.md 3.5): pinned to the newest message,
/// or the rows on screen with their offsets from the viewport's top, fully visible ones first. Back opens the
/// conversation around the first of them and puts it back at its offset (`expectReadingPlace(_:)`).
nonisolated package struct ReadingPlace: Sendable, Hashable {
    /// A row and its offset from the viewport's top.
    package struct Anchor: Sendable, Hashable {
        package let row: TimelineRowID
        package let offset: CGFloat
        /// Whether it is a gap row, which anchors only when no other row is visible.
        package let isGap: Bool

        package init(row: TimelineRowID, offset: CGFloat, isGap: Bool) {
            self.row = row
            self.offset = offset
            self.isGap = isGap
        }
    }

    /// The conversation's timeline it was read in.
    package let timeline: TimelineKey
    /// Whether the view followed the newest message.
    package let pinned: Bool
    /// The rows on screen.
    package let anchors: [Anchor]

    package init(timeline: TimelineKey, pinned: Bool, anchors: [Anchor]) {
        self.timeline = timeline
        self.pinned = pinned
        self.anchors = anchors
    }

    /// The first event on screen, which the conversation is opened around to put the place back.
    package var event: EventId? {
        events.first
    }

    /// The events on screen, fully visible ones first: the first the store still holds opens the conversation again.
    package var events: [EventId] {
        anchors.compactMap { anchor -> EventId? in
            if case .item(.event(let event)) = anchor.row {
                return event
            }
            return nil
        }
    }
}

extension TimelineViewController {
    /// Where the person reads the shown conversation now, nil while it shows no rows.
    package func readingPlace() -> ReadingPlace? {
        guard let model, !displayed.isEmpty else {
            return nil
        }
        let visible = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: visible)
        let anchors = (range.lowerBound..<range.upperBound).compactMap { index -> ReadingPlace.Anchor? in
            guard displayed.indices.contains(index) else {
                return nil
            }
            return ReadingPlace.Anchor(row: displayed[index].id, offset: table.rect(ofRow: index).minY - visible.minY, isGap: Self.isGap(displayed[index]))
        }
        let read = anchors.filter { !$0.isGap }
        return ReadingPlace(
            timeline: model.key, pinned: followsLiveEdge, anchors: read.filter { $0.offset >= 0 } + read.filter { $0.offset < 0 } + anchors.filter(\.isGap))
    }

    /// Puts `place` back the next time its conversation is shown from nothing (Go › Back): the first display of a model of
    /// that timeline opens where the person was reading, as a restyle does (`keepReadingPlace(of:)`).
    package func expectReadingPlace(_ place: ReadingPlace) {
        pendingPlace = place
    }

    /// A match in the still-open transcript changed only the viewport. Put it
    /// back in this frame, unless paging has already replaced the saved rows.
    package func restoreAfterPreview(_ place: ReadingPlace) -> Bool {
        guard model?.key == place.timeline, !displayed.isEmpty, table.numberOfRows == displayed.count,
            place.pinned ? shownHoldsNewest : place.anchors.contains(where: { index(of: $0.row) != nil })
        else { return false }
        cancelMessageLanding()
        let anchors = place.anchors.map { ReadingAnchor(row: $0.row, offset: $0.offset, isGap: $0.isGap) }
        restore(AnchorCapture(edge: place.pinned ? .pinned : .unpinned, anchors: anchors, focusedView: nil))
        return true
    }

    /// Turns an expected reading place into the kept reading of `model` when it is the place's conversation.
    func adoptExpectedPlace(for model: TimelineModel) {
        guard let place = pendingPlace else {
            return
        }
        pendingPlace = nil
        guard place.timeline == model.key else {
            return
        }
        keptReading = KeptReading(
            model: ObjectIdentifier(model), pinned: place.pinned,
            anchors: place.anchors.map { KeptReading.Anchor(row: $0.row, offset: $0.offset, isGap: $0.isGap) })
    }
}

extension TimelineViewController {
    /// The rows whose line about history from before this Mac changes between `old` and `new`: the row it leaves and the
    /// row it comes to, or the one row whose fix changed; none when it stays.
    static func historyKeysRows(from old: TimelineRowContext, to new: TimelineRowContext) -> Set<TimelineRowID> {
        guard old.historyKeys != new.historyKeys else {
            return []
        }
        return Set([old.historyKeys?.row, new.historyKeys?.row].compactMap(\.self))
    }
}

/// Which edge of a row a held anchor keeps in place.
nonisolated enum RowEdge {
    case top
    case bottom
}
