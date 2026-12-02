package import AppKit
package import FabricCore
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI

/// A timeline row's View Source, with readable formatting and direct access to the original event document.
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
    /// The persistent host for the source, progress and retry views.
    private let body = NSView()
    /// The account whose store the event is in: the window closes when that account leaves.
    package let account: AccountKey

    private let board: NSPasteboard
    private let time: TimeSource

    /// A window for `event` of `account`, while the local source is read.
    package init(event: String, account: AccountKey, board: NSPasteboard = .general, time: TimeSource = .system) {
        self.board = board
        self.time = time
        self.event = event
        self.account = account
        let window = ReferenceDialog.make(title: L10n.actionViewSource(), content: body, size: ReferenceWindow.sourceSize)
        super.init(window: window)
        window.delegate = self
        showBody(Self.readingView())
    }

    /// Starts another local read of the same event, with an app-owned progress indication.
    func beginReading() {
        guard result != nil else { return }
        result = nil
        showBody(Self.readingView())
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
            showBody(SourceDocumentView(source: source, title: AppCopy.sourceTitle(event), board: board, time: time))
        case .notStored:
            showBody(ReferenceSourceStatusView(text: text, font: FabricFont.font(.prefsDescription), waiting: false))
        case .unreadable:
            showBody(ReferenceSourceStatusView(
                text: text, font: FabricFont.font(.prefsDescription), waiting: false,
                retry: (ContentButton(title: L10n.designTryAgain(), style: .smallOutlined), { [weak self] in self?.retry?() })))
        }
    }

    /// Swaps the body without replacing the dialog's header or its constraints.
    private func showBody(_ view: NSView) {
        body.subviews.forEach { $0.removeFromSuperview() }
        view.frame = body.bounds
        view.autoresizingMask = [.width, .height]
        body.addSubview(view)
    }

    /// The window closes: `closed` runs once.
    package func windowWillClose(_ notification: Notification) {
        dismissed()
    }

    /// Ends the source read and releases the account presentation.
    func dismissed() {
        guard !ended else { return }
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

/// Keeps formatting and the original document in separate native views.
private final class SourceDocumentView: NSView {
    private let source: String
    private let title: String
    private let controls = NSStackView()
    private let mode = SegmentedControlView()
    private var documents: [String: ReferenceTextView] = [:]
    private var visibleDocument: ReferenceTextView?
    private let copy = ContentButton(title: L10n.sourceCopyOriginal(), style: .smallOutlined)
    private let board: NSPasteboard
    private let clock: OpenedClock
    private let tasks: ModelTasks
    private var confirmation: ModelTask?

    init(source: String, title: String, board: NSPasteboard, time: TimeSource) {
        self.board = board
        clock = .continuous(of: time)
        tasks = ModelTasks(census: ResourceCensus(activity: time.activity))
        self.source = source
        self.title = title
        super.init(frame: .zero)
        let confirmationWidth = ContentButton(title: L10n.sourceCopied(), style: .smallOutlined).intrinsicContentSize.width
        copy.widthAnchor.constraint(equalToConstant: max(confirmationWidth, copy.intrinsicContentSize.width)).isActive = true
        copy.setVoiceOverLabel(copy.title)
        copy.target = self
        copy.action = #selector(copySource)
        controls.orientation = .horizontal
        controls.spacing = FabricMetric[.space8]
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        if let formatted = Self.formatted(source) {
            mode.setAccessibilityLabel("Source display")
            mode.show([StripItem(id: "formatted", title: "Formatted"), StripItem(id: "original", title: "Original")],
                      selected: "formatted") { [weak self] id in
                guard let self else { return }
                showText(id == "original" ? source : formatted, mode: id)
            }
            controls.addArrangedSubview(mode)
            showText(formatted, mode: "formatted")
        } else {
            showText(source, mode: "original")
        }
        controls.addArrangedSubview(copy)
        let inset = FabricMetric[.space12]
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            controls.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
            controls.topAnchor.constraint(equalTo: topAnchor, constant: inset),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func showText(_ text: String, mode: String) {
        // The attached window owns this view throughout the synchronous mode change.
        let host = unsafe window
        let reading = (host?.firstResponder as? NSView).flatMap { responder in
            visibleDocument.map { responder.isDescendant(of: $0) }
        } == true
        visibleDocument?.isHidden = true
        let view = documents[mode] ?? makeDocument(text)
        documents[mode] = view
        view.isHidden = false
        visibleDocument = view
        if reading { host?.makeFirstResponder(view.documentView) }
    }

    private func makeDocument(_ text: String) -> ReferenceTextView {
        let view = ReferenceTextView(text: text, title: title, font: FabricFont.font(.viewSource), size: bounds.size)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: FabricMetric[.space8]),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        return view
    }

    @objc private func copySource() {
        board.clearContents()
        guard board.setString(source, forType: .string) else { return }
        displayCopyTitle(L10n.sourceCopied())
        confirmation?.cancel()
        let clock = clock
        confirmation = tasks.spawnCancellable { [weak self] in
            do { try await clock.sleep(for: .seconds(2)) } catch { return }
            self?.displayCopyTitle(L10n.sourceCopyOriginal())
        }
    }

    private func displayCopyTitle(_ label: String) {
        let title = NSMutableAttributedString(attributedString: copy.attributedTitle)
        title.mutableString.setString(label)
        copy.attributedTitle = title
        copy.setVoiceOverLabel(label)
    }

    /// Regular JSON gets an indented reading view. The parser is bounded independently of the raw viewer.
    private static func formatted(_ source: String) -> String? {
        guard source.utf8.count <= 1_000_000,
              let value = try? JSONSerialization.jsonObject(with: Data(source.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
