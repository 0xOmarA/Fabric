internal import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricStore
package import FabricPresentation
internal import FabricRuntime
internal import FabricSync

/// The jump flash of a message a person landed on (DESIGN.md 3.6.5, 2.6.8, C40): a search result, a link in a message or
/// from another app, a thread reply, Mentions and Pins open the conversation on a window centred on the event; once the
/// event's row shows it takes `jumpFlashTint` with its 3 pt `jumpFlashBar` for `jumpFlash` (1 s, on the window's injected
/// clock), then the row shows nothing of it: no tint stays (the owner's report of 2026-11-17: a highlight that never
/// stops). A click, a scroll or a key during the second neither ends it early nor keeps it. A second landing on the same
/// message flashes it again. A search's matched words stay on `searchMatchFill` until another result is chosen (a new
/// jump, or another timeline shown).
///
/// ```swift
/// timeline.show(model, history: pagination)
/// timeline.flashSearchResult(event, marks: ["glass"])
/// ```
extension TimelineViewController {
    /// A covered transcript may have measured a distant row without typesetting
    /// its neighbours. Fill the destination while the source page is still visible.
    package func prepareLanding(at event: EventId) async {
        guard let model, let width = layoutWidth, let row = jumpRow(of: event),
              table.numberOfRows == displayed.count else { return }
        var screen = scrollView.contentView.bounds
        guard !screen.isEmpty else { return }
        screen.origin.y = replyJumpDestination(row: row)
        let rows = table.rows(in: screen)
        guard rows.length > 0 else { return }
        let items = Array(displayed[rows.lowerBound..<rows.upperBound])
        let layout = environment.textLayout
        await layout.prepare(layout.unprepared(items, in: model.key, width: width), in: model.key)
    }

    /// Uses the reply jump for a link whose target is already in this transcript, including a settled outgoing echo.
    @discardableResult
    package func jumpToLoadedMessage(_ event: EventId, animated: Bool = true, landed: @escaping () -> Void = {}) -> Bool {
        guard let row = jumpRow(of: event) else { return false }
        jumpToReplyOriginal(event, row: row, select: false, animated: animated, landed: landed)
        return true
    }

    /// Whether a transit between two positions is awaiting another animation frame.
    package var isAnimatingMessageLanding: Bool { replyJumpScroll != nil }

    package func jumpRow(of event: EventId) -> Int? {
        index(of: .item(.event(event))) ?? displayed.firstIndex { Self.shows(event, $0) }
    }

    /// Drops a superseded link's flash and scroll, including a thread whose old target is still paging in.
    package func cancelMessageLanding() {
        stopSeekingOriginal()
        replyJumpScroll = nil
        guard searchJump != nil else { return }
        searchJump = nil
        refreshVisibleMatches()
    }

    /// Brings a reply's original to the middle of this transcript and flashes it on arrival.
    func jumpToReplyOriginal(_ event: EventId, row: Int, select: Bool, animated: Bool = true, landed: @escaping () -> Void = {}) {
        let viewport = scrollView.contentView.bounds
        let destination = replyJumpDestination(row: row)
        replyJumpScroll = nil
        if !select { table.deselectAll(nil) }
        if table.rowsHeight <= viewport.height || abs(destination - viewport.minY) < 1 {
            landReplyJump(event, row: row, select: select, landed: landed)
            return
        }
        if !animated || environment.options.options.motion == .reduced {
            scroll(toY: destination)
            landReplyJump(event, row: row, select: select, landed: landed)
            return
        }
        replyJumpScroll = ReplyJumpScroll(event: event, started: environment.clock.now(), selects: select, landed: landed)
        environment.scheduler.requestFrame(for: self)
    }

    /// Eases the actual scroll position so rows, the date pill, and the scroller move together.
    func advanceReplyJump(on tick: FrameTick) {
        guard var jump = replyJumpScroll else { return }
        // The scheduler can revisit this client in the same refresh while other clients apply their updates.
        if jump.lastTick == tick {
            environment.scheduler.requestFrame(for: self)
            return
        }
        guard let row = jumpRow(of: jump.event) else {
            replyJumpScroll = nil
            return
        }
        let destination = replyJumpDestination(row: row)
        let elapsed = jump.started.duration(to: environment.clock.now())
        let progress = min(elapsed / MotionToken.standard.duration, 1)
        if progress >= 1 || environment.options.options.motion == .reduced {
            replyJumpScroll = nil
            scroll(toY: destination)
            landReplyJump(jump.event, row: row, select: jump.selects, landed: jump.landed)
            return
        }
        let remaining = 1 - progress
        // Apply the remaining fraction from the current position so a history prepend can move both the row and viewport.
        let origin = scrollView.contentView.bounds.minY
        let ratio = remaining / jump.remaining
        let next = destination + (origin - destination) * ratio * ratio * ratio
        jump.remaining = remaining
        jump.lastTick = tick
        replyJumpScroll = jump
        scroll(toY: next)
        environment.scheduler.requestFrame(for: self)
    }

    private func replyJumpDestination(row: Int) -> CGFloat {
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = messageLandingOrigin(row: row)
        return clip.constrainBoundsRect(bounds).minY
    }

    private func landReplyJump(_ event: EventId, row: Int, select: Bool, landed: () -> Void) {
        if select { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        flashSearchResult(event, marks: [])
        landed()
    }

    /// Reuse an open search preview only when this window of rows can give the hit
    /// its full context. Near an unloaded edge the caller reads a new centred page.
    package func revealLoadedPreview(of event: EventId) -> Bool {
        guard let model, case .loaded(let page) = model.content, inlineEdit == nil,
            isViewLoaded, !view.isHiddenOrHasHiddenAncestor, let row = jumpRow(of: event),
            table.numberOfRows == displayed.count, page.value.items.contains(where: { Self.shows(event, $0) })
        else { return false }
        let viewport = scrollView.contentView.bounds
        let height = viewport.height
        guard height > 0 else { return false }
        let match = table.rect(ofRow: row)
        let origin = match.midY - height / 2
        if origin < 0, case .stored = page.value.older { return false }
        if origin + height > table.rowsHeight, page.value.storedAfter { return false }
        cancelMessageLanding()
        table.deselectAll(nil)
        focus = .none
        // Let the highlight move between matches that are already in view.
        // Only move the transcript if the next one would be cut off or covered.
        let top = viewport.minY + max(newLineRest, stickyDate.metrics.dividerHeight + 8)
        if match.minY < top || match.maxY > viewport.maxY {
            scroll(toY: messageLandingOrigin(row: row))
        }
        return true
    }

    /// Flashes the row of `event` once it shows, marking `marks` in its text.
    package func flashSearchResult(_ event: EventId, marks: [String]) {
        replyJumpScroll = nil
        jumpNumber += 1
        searchJump = TimelineSearchJump(event: event, room: model?.key.room, marks: marks, phase: .waiting)
        refreshVisibleMatches()
        flashVisibleLanding()
        if searchJump?.phase == .waiting { environment.scheduler.requestFrame(for: self) }
    }

    /// Takes back `jump` after the same timeline was shown again (a restyle for the appearance or the text size), its
    /// flash where it was: the flash still ends on its own clock.
    package func restoreSearchJump(_ jump: TimelineSearchJump?) {
        guard let jump, let model, model.key.room == jump.room else {
            return
        }
        searchJump = jump
        refreshVisibleMatches()
    }

    /// Find in Conversation marks visible hits without selecting, scrolling to
    /// or acknowledging a message. Only an explicit choice gets the row flash.
    package func showFindMatches(from page: SearchResultsPageController?) {
        guard page != nil || adjacentResults != nil else { return }
        adjacentResults = page
        refreshVisibleMatches()
    }

    private func refreshVisibleMatches() {
        table.enumerateAvailableRowViews { view, index in
            if let view = view as? TimelineRowView, displayed.indices.contains(index) {
                showJump(in: view, item: displayed[index])
            }
        }
    }

    /// Gives `view`, showing `item`, the jump's flash when it is the jump's row, none otherwise; the jump's row showing
    /// for the first time starts the flash.
    func showJump(in view: TimelineRowView, item: TimelineItem) {
        let nearby: [String]?
        if let adjacentResults, let room = model?.key.room, let event = item.shownEvent {
            nearby = adjacentResults.markedWords(for: event, in: room)
        } else {
            nearby = nil
        }
        guard var jump = searchJump, Self.shows(jump.event, item) else {
            view.showJump(nil, marks: nearby ?? [], options: environment.options.options)
            return
        }
        if jump.phase == .waiting {
            guard !applyingUpdate, let row = index(of: item.id),
                  table.rect(ofRow: row).intersects(scrollView.contentView.documentVisibleRect) else {
                view.showJump(nil, marks: [], options: environment.options.options)
                return
            }
            let started = environment.clock.now()
            jump.phase = .flashing
            jump.flash = started..<started.advanced(by: MotionToken.jumpFlash.duration)
            searchJump = jump
            startFlash(until: started.advanced(by: MotionToken.jumpFlash.duration), number: jumpNumber)
        }
        view.showJump(jump.phase, marks: nearby ?? jump.marks, options: environment.options.options)
    }

    /// Starts a pending flash after the viewport has reached its target, even when AppKit already loaded that row.
    func flashVisibleLanding() {
        guard let jump = searchJump, jump.phase == .waiting, let row = jumpRow(of: jump.event),
              table.rect(ofRow: row).intersects(scrollView.contentView.documentVisibleRect),
              let view = table.rowView(atRow: row, makeIfNecessary: true) as? TimelineRowView else { return }
        showJump(in: view, item: displayed[row])
    }

    /// Whether `item` shows `event`: its stored event, or the user's own message whose row keeps its echo's identity
    /// after the server named its event (DC 12.6).
    package static func shows(_ event: EventId, _ item: TimelineItem) -> Bool {
        item.id == .item(.event(event)) || TimelineRowHeader.header(of: item.content)?.event == event
    }

    /// Ends the flash of jump `number` at `deadline` on the environment's clock.
    private func startFlash(until deadline: ContinuousClock.Instant, number: UInt64) {
        let clock = environment.clock
        tasks.spawn { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            self?.flashEnded(number: number)
        }
    }

    /// The flash of jump `number` ended: its row shows nothing of it any more, unless another jump replaced it.
    private func flashEnded(number: UInt64) {
        guard number == jumpNumber, var jump = searchJump, jump.phase == .flashing else {
            return
        }
        jump.phase = .ended
        searchJump = jump
        refreshVisibleMatches()
    }
}

/// The in-flight scroll to a reply's original, timed by the window's clock.
struct ReplyJumpScroll {
    let event: EventId
    let started: ContinuousClock.Instant
    let selects: Bool
    let landed: () -> Void
    var remaining = 1.0
    var lastTick: FrameTick?
}

/// The search result a timeline was opened at.
nonisolated package struct TimelineSearchJump: Sendable, Equatable {
    package let event: EventId
    /// The room of the timeline it was opened in.
    package let room: RoomId?
    /// The words its text marks.
    package let marks: [String]
    /// Where its flash is.
    package var phase: JumpFlashPhase
    /// When the flash ran, on the window's clock, once the row showed.
    package var flash: Range<ContinuousClock.Instant>?

    /// A jump to `event` in `room`'s timeline marking `marks`, its flash in `phase`.
    package init(event: EventId, room: RoomId?, marks: [String], phase: JumpFlashPhase) {
        self.event = event
        self.room = room
        self.marks = marks
        self.phase = phase
    }
}

/// Where a jump flash is.
nonisolated package enum JumpFlashPhase: Sendable, Equatable {
    /// The row has not shown yet.
    case waiting
    /// The row shows `jumpFlashTint` and its bar, for `jumpFlash` from when it first showed.
    case flashing
    /// The flash ended: the row shows no tint and no bar (a search's matched words stay marked).
    case ended
}
