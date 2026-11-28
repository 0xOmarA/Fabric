internal import AppKit
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI

/// Conversation › Jump to Date… and the header's ⋯ item (DC 9.9): the user chooses a day in a calendar, and the shown
/// conversation's transcript opens at the first message sent on or after its start. Offered only in a joined
/// conversation whose server answers `/timestamp_to_event` (v1.6) to an account that may use it; the menus hide the item
/// otherwise (`ConversationMenuRules`). The transcript says the day being found, a day with no message after it, and a
/// failed jump with Try Again (C-164), as it says a linked message being loaded.
extension MainWindowController {
    /// Whether Jump to Date… applies now: a joined conversation shows its transcript and the account may jump.
    var canJumpToDate: Bool {
        guard let model = messageTimeline.model else { return false }
        return canJumpToDate(in: model)
    }

    /// Checks the specific conversation that supplied a date control.
    private func canJumpToDate(in model: TimelineModel) -> Bool {
        guard let session, lockedSlots.state == .active, case .joined = conversation, model.room == session.shownRoom
        else {
            return false
        }
        return TimelineModel.offersJumpToDate(session.capabilities.current)
    }

    /// Asks for the day, then opens the shown transcript there.
    func jumpToDate() {
        guard let model = messageTimeline.model else { return }
        chooseDate(in: model)
    }

    /// Applies the native menu choice to its originating transcript regardless of the keyboard's current pane.
    func handleDatePillJump(_ jump: DatePillJump, in model: TimelineModel) {
        guard timeline.model === model, canJumpToDate(in: model), model.freshness != .offline else { return }
        switch jump {
        case .day(let day):
            model.focus(at: day, direction: .forward)
        case .beginning:
            model.focusAtBeginning()
        case .calendar:
            chooseDate(in: model)
            return
        }
    }

    /// The toolbar and date pill both open the same calendar and report through the same path.
    private func chooseDate(in model: TimelineModel) {
        guard canJumpToDate(in: model), let session else { return }
        let today = TimeFormatter.date(of: parts.echoClock.now())
        session.ui.chooseDate(latest: today, calendar: model.formatter.calendar, on: window) { [weak self, weak model] answer in
            guard case .chosen(let day) = answer, let self, let model,
                self.timeline.model === model || self.messageTimeline.model === model, self.canJumpToDate(in: model)
            else {
                return
            }
            model.focus(at: day, direction: .forward)
        }
    }
}
