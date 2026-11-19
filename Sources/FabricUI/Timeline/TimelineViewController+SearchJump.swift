internal import AppKit
package import FabricCore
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
    /// Flashes the row of `event` once it shows, marking `marks` in its text.
    package func flashSearchResult(_ event: EventId, marks: [String]) {
        jumpNumber += 1
        searchJump = TimelineSearchJump(event: event, room: model?.key.room, marks: marks, phase: .waiting)
        table.enumerateAvailableRowViews { view, row in
            if let view = view as? TimelineRowView, displayed.indices.contains(row) {
                showJump(in: view, item: displayed[row])
            }
        }
    }

    /// Takes back `jump` after the same timeline was shown again (a restyle for the appearance or the text size), its
    /// flash where it was: the flash still ends on its own clock.
    package func restoreSearchJump(_ jump: TimelineSearchJump?) {
        guard let jump, let model, model.key.room == jump.room else {
            return
        }
        searchJump = jump
        table.enumerateAvailableRowViews { view, row in
            if let view = view as? TimelineRowView, displayed.indices.contains(row) {
                showJump(in: view, item: displayed[row])
            }
        }
    }

    /// Gives `view`, showing `item`, the jump's flash when it is the jump's row, none otherwise; the jump's row showing
    /// for the first time starts the flash.
    func showJump(in view: TimelineRowView, item: TimelineItem) {
        guard var jump = searchJump, Self.shows(jump.event, item) else {
            view.showJump(nil, marks: [], options: environment.options.options)
            return
        }
        if jump.phase == .waiting {
            let started = environment.clock.now()
            jump.phase = .flashing
            jump.flash = started..<started.advanced(by: MotionToken.jumpFlash.duration)
            searchJump = jump
            startFlash(until: started.advanced(by: MotionToken.jumpFlash.duration), number: jumpNumber)
        }
        view.showJump(jump.phase, marks: jump.marks, options: environment.options.options)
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
        table.enumerateAvailableRowViews { view, row in
            if let view = view as? TimelineRowView, displayed.indices.contains(row) {
                showJump(in: view, item: displayed[row])
            }
        }
    }
}

/// The search result a timeline was opened at.
nonisolated package struct TimelineSearchJump: Sendable, Equatable {
    /// The event.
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
