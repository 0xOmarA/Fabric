internal import AppKit
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import Observation

/// Conversation › Jump to Date… and the header's ⋯ item (DC 9.9): the user chooses a day in a calendar, and the shown
/// conversation's transcript opens at the first message sent on or after its start. Offered only in a joined
/// conversation whose server answers `/timestamp_to_event` (v1.6) to an account that may use it; the menus hide the item
/// otherwise (`ConversationMenuRules`). A day with no message after it, or a jump that fails, is said in a message.
extension MainWindowController {
    /// Whether Jump to Date… applies now: a joined conversation shows its transcript and the account may jump.
    var canJumpToDate: Bool {
        guard let session, lockedSlots.state == .active, case .joined = conversation, let model = messageTimeline.model,
            model.room == session.shownRoom
        else {
            return false
        }
        return TimelineModel.offersJumpToDate(session.capabilities.current)
    }

    /// Asks for the day, then opens the shown transcript there.
    func jumpToDate() {
        guard canJumpToDate, let session, let model = messageTimeline.model else {
            return
        }
        let today = TimeFormatter.date(of: parts.echoClock.now())
        session.ui.chooseDate(latest: today, calendar: model.formatter.calendar, on: window) { [weak self, weak model] answer in
            guard case .chosen(let day) = answer, let self, let model, self.messageTimeline.model === model else {
                return
            }
            model.focus(at: day, direction: .forward)
            self.reportDateJump(of: model)
        }
    }

    /// Once the jump `model` resolves, tells the user when it found no message or failed; a landed jump shows itself.
    private func reportDateJump(of model: TimelineModel) {
        guard messageTimeline.model === model else {
            return
        }
        switch model.dateJump {
        case .resolving, .waitingForOwner:
            _ = withObservationTracking {
                model.dateJump
            } onChange: { [weak self, weak model] in
                MainActor.assumeIsolated {
                    self?.tasks.onNextTurn { [weak self, weak model] in
                        guard let model else {
                            return
                        }
                        self?.reportDateJump(of: model)
                    }
                }
            }
        case .noEventInDirection:
            session?.ui.inform(L10n.jumpToDateNothingAfter(), on: window)
        case .failed:
            session?.ui.inform(L10n.jumpToDateFailed(), on: window)
        case .idle, .landed, .outsideRange, .notOffered:
            return
        }
    }
}
