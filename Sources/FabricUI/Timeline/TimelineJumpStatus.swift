package import AppKit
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

/// The view of a `TimelineJumpStatus`: its line, centred over the transcript, and Try Again under it when offered.
@MainActor
package final class TimelineJumpStatusView: NSView {
    /// The line.
    package let label = NSTextField(wrappingLabelWithString: "")
    /// Try Again.
    package let retry = NSButton(title: L10n.timelineJumpTryAgain(), target: nil, action: nil)
    /// What it shows.
    package private(set) var status = TimelineJumpStatus.hidden

    /// A hidden status.
    init() {
        super.init(frame: .zero)
        label.alignment = .center
        label.textColor = FabricColor.color(.metaText)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        retry.bezelStyle = .rounded
        addSubview(label)
        addSubview(retry)
        isHidden = true
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `status`.
    func show(_ status: TimelineJumpStatus) {
        guard status != self.status else {
            return
        }
        self.status = status
        label.stringValue = status.text ?? ""
        retry.isHidden = !status.offersRetry
        isHidden = status == .hidden
        needsLayout = true
    }

    /// The line across the width, Try Again centred under it.
    package override func layout() {
        super.layout()
        let width = max(bounds.width - 32, 0)
        let labelHeight = label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height
        let buttonSize = retry.isHidden ? .zero : retry.fittingSize
        let total = labelHeight + (retry.isHidden ? 0 : 8 + buttonSize.height)
        let top = (bounds.height - total) / 2
        label.frame = NSRect(x: 16, y: top, width: width, height: labelHeight)
        retry.frame = NSRect(x: ((bounds.width - buttonSize.width) / 2).rounded(), y: top + labelHeight + 8, width: buttonSize.width, height: buttonSize.height)
    }

    /// Top-down, as the transcript lays out.
    package override var isFlipped: Bool {
        true
    }

    /// Only Try Again takes clicks; the rows under the line keep theirs and the transcript keeps scrolling.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !retry.isHidden else {
            return nil
        }
        let hit = super.hitTest(point)
        return hit === retry || hit?.isDescendant(of: retry) == true ? hit : nil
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
