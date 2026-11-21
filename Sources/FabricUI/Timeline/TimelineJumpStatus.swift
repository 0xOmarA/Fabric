package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricStrings

/// What the transcript says about a linked message it was opened at (a permalink, a search result, a notification;
/// ES 1.8.5, DC 7.5) while the message is not on screen: that it is on its way, or why it cannot be shown. The model's
/// focus decides it (`EventFocus`): a fetch that has not answered yet shows "Loading the linked message…", and the
/// fetch's own end (an answer, or the request's deadline) turns it into the message or into a reason; one that could
/// not be loaded offers Try Again. A message on screen, and a timeline not opened at a message, show nothing.
nonisolated package enum TimelineJumpStatus: Sendable, Equatable {
    /// Nothing to say.
    case hidden
    /// The message is being fetched.
    case loading
    /// The server has no such message in the conversation.
    case notFound
    /// The account may not see the message.
    case forbidden
    /// Fetching it failed; it can be asked for again.
    case failed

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

    /// Whether it offers Try Again.
    var offersRetry: Bool {
        self == .failed
    }
}

/// Adapts the timeline's focus status to the shared transcript notice.
@MainActor
package final class TimelineJumpStatusView: TranscriptLinkStatusView {
    /// The native Retry control that the timeline wires to its request.
    package var retry: NSButton { retryControl }

    /// The current value supplied by the event focus model.
    package private(set) var status = TimelineJumpStatus.hidden

    /// Starts without a linked-message notice.
    init() {
        super.init(retryTitle: L10n.timelineJumpTryAgain(), font: .systemFont(ofSize: NSFont.systemFontSize), ink: FabricColor.color(.metaText))
    }

    /// The timeline builds its notice in code.
    package required init?(coder: NSCoder) { nil }

    /// Refreshes the notice when the link request changes state.
    func show(_ status: TimelineJumpStatus) {
        guard status != self.status else { return }
        self.status = status
        display(status.text, allowsRetry: status.offersRetry)
    }
}

extension TimelineViewController {
    /// Shows what the transcript says about the linked message it was opened at (`TimelineJumpStatus`).
    func updateJumpStatus(of model: TimelineModel) {
        let shown = Set(displayed.compactMap(\.shownEvent))
        jumpStatus.show(TimelineJumpStatus.of(model.focus) { shown.contains($0) })
    }

    /// Try Again under a linked message that could not be loaded: asks for it once more.
    @objc func retryJump(_ sender: Any?) {
        model?.retryFocus()
    }
}
