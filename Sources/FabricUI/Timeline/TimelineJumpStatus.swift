internal import Foundation
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricStrings

/// The jump status of a timeline's focus.
extension TimelineJumpStatus {
    /// The status of a timeline whose focus is `focus` and which shows the rows `shows` says it shows.
    static func of(_ focus: EventFocus, shows: (EventId) -> Bool) -> TimelineJumpStatus {
        switch focus {
        case .none, .placed: .hidden
        case .placing(let event), .waitingForOwner(let event): shows(event) ? .hidden : .loading
        case .notFound: .notFound
        case .forbidden: .forbidden
        case .unavailable, .storeFailed: .failed
        }
    }

    /// The words it shows; none when hidden.
    var text: String? {
        switch self {
        case .hidden: nil
        case .loading: L10n.timelineJumpLoading()
        case .notFound: L10n.timelineJumpNotFound()
        case .forbidden: L10n.timelineJumpForbidden()
        case .failed: L10n.timelineJumpFailed()
        }
    }
}

extension TimelineViewController {
    /// Shows what the transcript says about the linked message it was opened at (`TimelineJumpStatus`).
    func updateJumpStatus(of model: TimelineModel) {
        if let date = Self.dateJumpStatus(model.dateJump, day: model.dateJumpDay, formatter: model.formatter) {
            jumpStatus.show(date.status, text: date.text)
            return
        }
        let shown = Set(displayed.compactMap(\.shownEvent))
        let status = TimelineJumpStatus.of(model.focus) { shown.contains($0) }
        jumpStatus.show(status, text: status.text)
    }

    /// What the transcript says about a jump to a date, and which status shows it (C-164): the day being looked up, a day
    /// with no message on or after it, or a failed jump with Try Again; nil when no jump to a date is to be said.
    static func dateJumpStatus(_ jump: DateJump, day: Date?, formatter: TimeFormatter) -> (status: TimelineJumpStatus, text: String)? {
        let words = day.map { formatter.day(of: ServerInstant(milliseconds: Int64(($0.timeIntervalSince1970 * 1_000).rounded()))) }
        switch jump {
        case .resolving, .waitingForOwner:
            return (.loading, words.map { L10n.jumpToDateFinding(day: $0) } ?? L10n.timelineJumpLoading())
        case .noEventInDirection:
            return (.notFound, words.map { L10n.jumpToDateNothingOnOrAfter(day: $0) } ?? L10n.jumpToDateNothingAfter())
        case .failed:
            return (.failed, words.map { L10n.jumpToDateFailedOn(day: $0) } ?? L10n.jumpToDateFailed())
        case .idle, .landed, .outsideRange, .notOffered:
            return nil
        }
    }

    /// Try Again under a linked message, or a jump to a date, that failed: asks for it once more.
    @objc func retryJump(_ sender: Any?) {
        if case .failed = model?.dateJump {
            model?.retryDateJump()
        } else {
            model?.retryFocus()
        }
    }
}
