internal import AppKit
internal import Foundation
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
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
            showJumpStatus(date.status, text: date.text)
            return
        }
        // Only an unresolved jump asks about a row, and it asks about one event.
        // Leave ordinary frames, including every incoming message, out of the search.
        let status = TimelineJumpStatus.of(model.focus) { event in
            displayed.contains { $0.shownEvent == event }
        }
        showJumpStatus(status, text: status.text)
    }

    /// How long a linked message's or a day's fetch runs before the transcript shows that it is loading, the grace every
    /// cold read gives before it reveals progress (DESIGN.md 3.31.4). One that lands sooner opens on the message with no
    /// line shown for a frame before it (a search result showed "Loading the linked message…" for one frame).
    package static let jumpLoadingGrace = Duration.milliseconds(150)

    /// Shows `status`. A loading line takes its status and words at once, so the transcript knows a jump is under way,
    /// but stays hidden until the fetch has run `jumpLoadingGrace`. Every other status shows at once and drops a loading
    /// line still waiting.
    private func showJumpStatus(_ status: TimelineJumpStatus, text: String?) {
        guard status != .hidden || loadedJumpStatus != nil else { return }
        guard status == .loading, jumpStatus.status != .loading || jumpLoadingReveal != nil else {
            jumpLoadingReveal?.cancel()
            jumpLoadingReveal = nil
            jumpStatus.show(status, text: text)
            return
        }
        // A failure shown before (Try Again was pressed) goes at once.
        jumpStatus.show(.loading, text: text)
        jumpStatus.isHidden = true
        guard jumpLoadingReveal == nil else {
            return
        }
        let clock = environment.clock
        let deadline = clock.now().advanced(by: Self.jumpLoadingGrace)
        jumpLoadingReveal = jumpLoadingDelay.spawnCancellable { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else {
                return
            }
            self.jumpLoadingReveal = nil
            if self.jumpStatus.status == .loading {
                self.jumpStatus.isHidden = false
            }
        }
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
