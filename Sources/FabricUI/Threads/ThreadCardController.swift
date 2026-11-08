package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricSync
internal import FabricTextLayout
internal import FabricStrings

/// The thread card (DESIGN.md C54, Slack's thread pane): a second card beside the conversation, holding one thread: its
/// header (Slack's 45 pt title row: "Thread" and the ⋯ and close capsule) for the right card's header slot, the root and every
/// reply in a timeline of their own, and a composer that belongs to the thread (`ComposerModel(timeline: .thread(root:))`), so everything typed there
/// goes into the thread. Nothing dims: both cards stay live.
///
/// Rows of the card act on the card's composer: Reply answers within the thread (an `m.thread` relation with
/// `m.in_reply_to` naming the message, `is_falling_back` false) and Edit loads the message here; every other action and
/// interaction goes to the window's handler (`fallback`), which treats them as it treats the conversation's.
///
/// ```swift
/// let card = ThreadCardController(makeTimeline: { actions, typing in TimelineViewController(environment: environment(actions, typing)) })
/// card.show(ThreadCardContent(room: room, root: root, roomName: name, kind: .channel), model: model, history: pagination, composer: composer)
/// ```
package final class ThreadCardController: NSViewController {
    /// The card's timeline.
    package let timeline: TimelineViewController
    /// The header.
    package let header = ThreadCardHeader()
    /// The header as the right card's header slot holds it, level with the conversation header (3.3.3).
    package let headerSlot = NSViewController()
    /// The composer's scroll view.
    private let composerScroll = NSScrollView()
    /// The rounded box around the composer, with its placeholder.
    private let composerBox = ThreadComposerBox()
    /// The observation of the composer's text, which hides the placeholder while it holds any.
    private var textObservation: NotificationObservation?
    /// The thread's composer, while a thread is shown.
    package private(set) var composer: ComposerController?
    /// What the card shows.
    package private(set) var content: ThreadCardContent?
    /// Where actions the card does not take itself go: the window's timeline handler.
    package weak var fallback: (any TimelineActionHandling)?
    /// Where the composer's host calls go, other than the card's own (the window's pane).
    package weak var composerHost: (any ComposerHost)?
    /// Where the composer's questions go.
    package weak var composerPrompts: (any ComposerPrompting)?
    /// The window the card is in, set by the window controller.
    package weak var hostWindow: NSWindow?
    /// Called when the close button is pressed or Escape is pressed with focus in the card.
    package var onClose: () -> Void = {}
    /// Called when ⋯ is pressed, with the button to anchor the root's menu to.
    package var onMore: (NSView) -> Void = { _ in }
    /// The newest own message a timeline shows, which Up in an empty composer edits (the window's rule).
    package var newestOwnMessage: (TimelineViewController) -> EditableMessageLookup = { _ in .none }
    /// The relay the timeline sends its actions through.
    private let relay: ThreadActionRelay

    /// The composer area's height: the 48 pt box and its margins.
    package static let composerHeight: CGFloat = 72

    /// A card whose timeline `makeTimeline` builds over the action handler and the typing handler it is given: keys
    /// typed while the card's timeline has focus go to the card's composer, never the conversation's.
    package init(makeTimeline: (_ actions: any TimelineActionHandling, _ typing: @escaping (NSEvent) -> TypingDisposition) -> TimelineViewController) {
        let relay = ThreadActionRelay()
        self.relay = relay
        timeline = makeTimeline(relay) { [weak relay] event in
            relay?.card?.forwardTyping(event) ?? .notHandled
        }
        super.init(nibName: nil, bundle: nil)
        relay.card = self
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header, the timeline and the composer area.
    override package func loadView() {
        let container = ThreadCardView()
        container.onEscape = { [weak self] in
            self?.onClose()
        }
        addChild(timeline)
        container.addSubview(timeline.view)
        headerSlot.view = header
        headerSlot.preferredContentSize = NSSize(width: 0, height: ThreadCardHeader.height)
        composerScroll.hasVerticalScroller = true
        composerScroll.autohidesScrollers = true
        composerScroll.borderType = .noBorder
        composerScroll.drawsBackground = false
        composerBox.addSubview(composerScroll)
        container.addSubview(composerBox)
        header.onClose = { [weak self] in
            self?.onClose()
        }
        header.onMore = { [weak self] anchor in
            self?.onMore(anchor)
        }
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        container.setAccessibilityLabel(L10n.threadCardTitle())
        view = container
    }

    /// Frames the header at the top, the composer at the bottom and the timeline between them.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let composerHeight = composer == nil ? 0 : Self.composerHeight
        composerBox.isHidden = composer == nil
        composerBox.frame = CGRect(x: 16, y: 12, width: max(bounds.width - 32, 0), height: max(composerHeight - 24, 0))
        composerScroll.frame = composerBox.bounds.insetBy(dx: 10, dy: 6)
        timeline.view.frame = CGRect(x: 0, y: composerHeight, width: bounds.width, height: max(bounds.height - composerHeight, 0))
    }

    /// Shows the thread of `content`: `model` (the thread's timeline) in the card's timeline, with `composer`, which
    /// belongs to the thread.
    package func show(
        _ content: ThreadCardContent, root: TimelineItem?, model: TimelineModel, history: any PaginationRequesting, composer: ComposerController
    ) {
        loadViewIfNeeded()
        self.content = content
        timeline.threadRoot = root
        timeline.show(model, history: history)
        self.composer = composer
        composer.host = relay
        composer.prompts = composerPrompts
        composer.window = hostWindow
        composer.textView.isVerticallyResizable = true
        composer.textView.autoresizingMask = [.width]
        composerScroll.documentView = composer.textView
        composerBox.showsPlaceholder = composer.textView.string.isEmpty
        textObservation = NotificationObservation(
            center: .default, names: [NSText.didChangeNotification], object: composer.textView, delivery: .duringPost
        ) { [weak self, weak composer] in
            self?.composerBox.showsPlaceholder = composer?.textView.string.isEmpty ?? true
        }
        view.setAccessibilityLabel(L10n.threadCardLabel(replies: content.repliesWords))
        view.needsLayout = true
    }

    /// Names the thread's room again in the header: its facts were read after the card opened, or they changed.
    package func retitle(roomName: String, kind: ThreadRoomKind) {
        guard let content else {
            return
        }
        let renamed = ThreadCardContent(room: content.room, root: content.root, roomName: roomName, kind: kind, repliesWords: content.repliesWords)
        guard renamed != content else {
            return
        }
        self.content = renamed
        header.show(renamed)
    }

    /// Takes the thread away: the timeline lets go of its model and the composer of its view.
    package func clear() {
        timeline.threadRoot = nil
        timeline.hide()
        composerScroll.documentView = nil
        textObservation = nil
        composer = nil
        content = nil
    }

    /// A key typed while the card's timeline has focus: a key that types text moves focus into the thread's composer
    /// and lands there, as typing in the conversation's timeline lands in its composer.
    package func forwardTyping(_ event: NSEvent) -> TypingDisposition {
        guard TypingForward.isTyping(event), let composer, hostWindow?.makeFirstResponder(composer.textView) == true else {
            return .notHandled
        }
        composer.textView.keyDown(with: event)
        return .handled
    }

    /// Moves keyboard focus into the thread's composer.
    package func focusComposer() {
        guard let composer else {
            return
        }
        hostWindow?.makeFirstResponder(composer.textView)
    }

    /// A row action of the card's timeline: Reply and Reply in Thread answer within the thread in the card's composer,
    /// Edit loads the message there; the rest go to the window.
    fileprivate func perform(_ action: TimelineRowAction, on item: TimelineItem, in key: TimelineKey) {
        guard let composer, let content, case .item(.event(let event)) = item.id else {
            fallback?.perform(action, on: item, in: key)
            return
        }
        switch action {
        case .reply, .replyInThread:
            _ = composer.beginReply(to: event, thread: .thread(root: content.root))
            focusComposer()
        case .edit:
            guard case .message(let message) = item.content, message.header.authorship == .own else {
                return
            }
            composer.beginEdit(of: EditableMessage(event: event, document: message.document, mentions: message.mentions))
            focusComposer()
        case .react, .copy, .copyLink, .delete, .viewSource, .loadMissing, .tryAgain, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices,
            .sendAnyway, .deleteUnsent:
            fallback?.perform(action, on: item, in: key)
        }
    }

    /// The composer's Up in an empty field: the newest own message of the thread.
    fileprivate func lastOwnMessage() -> EditableMessageLookup {
        newestOwnMessage(timeline)
    }

    /// Escape with nothing to cancel gives focus to the card's timeline.
    fileprivate func returnFocus() {
        hostWindow?.makeFirstResponder(timeline.table)
    }

    /// Relays an interaction of a card row to the window.
    fileprivate func interact(_ interaction: RowInteraction, on item: TimelineItem, in key: TimelineKey, anchor: NSView?) {
        fallback?.interact(interaction, on: item, in: key, anchor: anchor)
    }

    /// Relays a link activation of a card row to the window.
    fileprivate func open(_ target: RegionTarget, in key: TimelineKey) {
        fallback?.open(target, in: key)
    }

    /// Relays a composer host call the card does not answer itself.
    fileprivate var host: (any ComposerHost)? {
        composerHost
    }
}

/// What the thread card shows: the thread's room and root, and the room's name and kind (Slack's header names no room
/// beside its open conversation, so the card's header shows neither).
nonisolated package struct ThreadCardContent: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The thread's root.
    package let root: EventId
    /// The room's name.
    package let roomName: String
    /// Whether the room is a private one (a lock) or a channel (a number sign).
    package let kind: ThreadRoomKind
    /// The reply count's words ("4 replies"), for the card's VoiceOver label.
    package let repliesWords: String

    /// Content from its parts.
    package init(room: RoomId, root: EventId, roomName: String, kind: ThreadRoomKind, repliesWords: String) {
        self.room = room
        self.root = root
        self.roomName = roomName
        self.kind = kind
        self.repliesWords = repliesWords
    }
}

/// The kind of the thread's room: a channel or a private room.
nonisolated package enum ThreadRoomKind: Sendable, Hashable {
    /// A public room: `number`.
    case channel
    /// A private room: `lock`.
    case privateRoom
}

/// The thread composer's box (DESIGN.md C54, Slack's reply field): a rounded field in `cardBackground` with a
/// `hairline` edge, and the "Reply…" placeholder while the field is empty.
final class ThreadComposerBox: NSView {
    /// The placeholder, over the field and never taking its clicks.
    private let placeholder = PassThroughLabel(labelWithString: L10n.threadCardReplyPlaceholder())
    /// Whether the placeholder shows.
    var showsPlaceholder = true {
        didSet { placeholder.isHidden = !showsPlaceholder }
    }

    /// An empty box.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        placeholder.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        placeholder.setAccessibilityElement(false)
        addSubview(placeholder)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The placeholder at the field's first line, above the field.
    override func layout() {
        super.layout()
        if subviews.last !== placeholder {
            addSubview(placeholder, positioned: .above, relativeTo: nil)
        }
        let size = placeholder.fittingSize
        placeholder.frame = CGRect(x: 14, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The box's fill and edge.
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        FabricColor.color(.cardBackground).setFill()
        shape.fill()
        FabricColor.color(.hairline).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        placeholder.textColor = FabricColor.color(.placeholder)
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A label that lets clicks through to the view under it.
final class PassThroughLabel: NSTextField {
    /// Never the target of a click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The card's view: Escape closes the card when nothing inside answered it.
final class ThreadCardView: NSView {
    /// Called on Escape.
    var onEscape: () -> Void = {}

    /// Escape closes the card.
    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }
}

/// The timeline's and the composer's handler, built before the card it forwards to.
private final class ThreadActionRelay: TimelineActionHandling, ComposerHost {
    /// The card, once built.
    weak var card: ThreadCardController?

    /// A row action.
    func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        card?.perform(action, on: item, in: timeline)
    }

    /// A link activation.
    func open(_ target: RegionTarget, in timeline: TimelineKey) {
        card?.open(target, in: timeline)
    }

    /// A row interaction.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        card?.interact(interaction, on: item, in: timeline, anchor: anchor)
    }

    /// Up in an empty composer: the thread's newest own message.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        card?.lastOwnMessage() ?? .none
    }

    /// A slash command goes to the window.
    func composer(_ composer: ComposerController, perform action: SlashAction) {
        card?.host?.composer(composer, perform: action)
    }

    /// Escape with nothing to cancel gives focus to the card's timeline.
    func composerReturnFocus(_ composer: ComposerController) {
        card?.returnFocus()
    }

    /// Tab moves along the window's key-view loop.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        card?.host?.composer(composer, moveFocus: direction)
    }

    /// Pasted text sent as a file goes to the window, placed in the thread.
    func composer(_ composer: ComposerController, sendAsFile text: String) {
        card?.host?.composer(composer, sendAsFile: text)
    }

    /// Attachment chips changed.
    func composerAttachmentsChanged(_ composer: ComposerController) {
        card?.view.needsLayout = true
    }

    /// Attachments go to the window, placed in the thread.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        card?.host?.composer(composer, sendAttachments: attachments, placement: placement)
    }

    /// A guest reached for an upload.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        card?.host?.composer(composer, needsFullAccountFor: action)
    }
}
