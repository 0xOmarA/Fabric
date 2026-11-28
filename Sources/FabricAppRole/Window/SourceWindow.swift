package import AppKit
package import FabricCore
internal import FabricComponents
internal import FabricUI

/// A timeline row's View Source (ES 1.8.5): the event's JSON exactly as the store holds it, in a read-only text view of
/// its own window, so the text can be selected and copied while the room stays usable.
///
/// The text is the stored bytes, not a re-serialisation, so keys, key order and numbers are what the server sent (an
/// encrypted event shows its encrypted envelope; a redacted one its redacted form).
///
/// ```swift
/// let source = SourceWindowController(event: event, account: account)
/// source.showWindow(nil)
/// ```
package final class SourceWindowController: NSWindowController, NSWindowDelegate {
    /// Runs once when the window closes (the person closed it, or its account left), so whoever keeps the controller
    /// lets it go with the event's text.
    package var closed: @MainActor () -> Void = {}
    /// The event shown.
    package let event: String
    /// The text shown.
    package var text: String {
        switch result {
        case .none: AppCopy.sourceReading
        case .source(let document): document
        case .notStored: AppCopy.sourceUnavailable
        case .unreadable: AppCopy.sourceReadFailed
        }
    }
    /// The last completed source read, nil while it is pending.
    package private(set) var result: EventSourceReading?
    /// The local read, supplied by the account's originating conversation.
    var retry: (() -> Void)?
    /// Whether this source window was dismissed before its read returned.
    private(set) var ended = false
    /// The account whose store the event is in: the window closes when that account leaves.
    package let account: AccountKey

    /// A window for `event` of `account`, while the local source is read.
    package init(event: String, account: AccountKey) {
        self.event = event
        self.account = account
        let title = AppCopy.sourceTitle(event)
        let window = ReferenceWindow.make(title: title, content: Self.readingView(), size: ReferenceWindow.sourceSize)
        super.init(window: window)
        window.delegate = self
    }

    /// Starts another local read of the same event, with an app-owned progress indication.
    func beginReading() {
        guard result != nil else { return }
        result = nil
        window?.contentView = Self.readingView()
    }

    /// The same progress view on the first read and every explicit retry.
    private static func readingView() -> ReferenceSourceStatusView {
        ReferenceSourceStatusView(text: AppCopy.sourceReading, font: FabricFont.font(.prefsDescription), waiting: true)
    }

    /// Installs the original JSON, a terminal missing explanation, or the retry offered for an unreadable store.
    package func show(_ result: EventSourceReading) {
        guard !ended else { return }
        self.result = result
        switch result {
        case .source(let source):
            let size = window?.contentView?.bounds.size ?? ReferenceWindow.sourceSize
            window?.contentView = ReferenceTextView(text: source, title: AppCopy.sourceTitle(event), font: FabricFont.font(.viewSource), size: size)
        case .notStored:
            window?.contentView = ReferenceSourceStatusView(text: text, font: FabricFont.font(.prefsDescription), waiting: false)
        case .unreadable:
            window?.contentView = ReferenceSourceStatusView(
                text: text, font: FabricFont.font(.prefsDescription), waiting: false,
                retry: (SetupCopy.tryAgain, { [weak self] in self?.retry?() }))
        }
    }

    /// The window closes: `closed` runs once.
    package func windowWillClose(_ notification: Notification) {
        ended = true
        retry = nil
        let closing = closed
        closed = {}
        closing()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Keeps the utility window next to its invoking conversation on the same physical display.
nonisolated enum SourceWindowPlacement {
    /// An inset from the conversation's trailing edge for a newly opened reader.
    private static let conversationInset = FabricMetric[.space24]

    /// Clamps a prior origin or the new conversation-relative origin into the display's visible frame.
    static func frame(size: CGSize, near conversation: CGRect, display: CGRect, previous: CGPoint?) -> CGRect {
        let width = min(size.width, display.width)
        let height = min(size.height, display.height)
        let origin = previous ?? CGPoint(x: conversation.maxX - width - conversationInset, y: conversation.midY - height / 2)
        return CGRect(
            x: min(max(origin.x, display.minX), display.maxX - width),
            y: min(max(origin.y, display.minY), display.maxY - height),
            width: width, height: height)
    }
}
