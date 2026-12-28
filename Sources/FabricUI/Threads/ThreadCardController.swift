package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
package import FabricSync
package import FabricTextLayout
internal import FabricStrings

/// The thread card (DESIGN.md C54, Slack's thread pane): a second card beside the conversation, holding one thread: its
/// header (Slack's title row: "Thread", ⋮ and close) for the right card's header slot, the root and every
/// reply in a timeline of their own, and a composer that belongs to the thread (`ComposerModel(timeline: .thread(root:))`), so everything typed there
/// goes into the thread. Nothing dims: both cards stay live.
///
/// Rows of the card act on the card's composer: Reply answers within the thread (an `m.thread` relation with
/// `m.in_reply_to` naming the message, `is_falling_back` false) and Edit loads the message here; every other action and
/// interaction goes to the window’s pane, which treats them as it treats the conversation's.
///
/// ```swift
/// let card = ThreadCardController(timeline: timeline)
/// let content = ThreadCardContent(room: room, root: root, roomName: name, kind: .channel, notEncrypted: false, repliesWords: words)
/// card.show(content, root: nil, model: model, history: pagination, composer: composer)
/// ```
package final class ThreadCardController: ProgrammaticViewController {
    package let timeline: TimelineViewController
    package let header = ThreadCardHeader()
    private var rootAboveViewport = false
    /// The header as the right card's header slot holds it, level with the conversation header (3.3.3).
    package let headerSlot = NSViewController()
    /// The thread's message box at the card's foot: the same surface as the conversation's ([C55]), with "Reply…".
    package let composerSurface: ComposerSurfaceView
    /// The thread's composer, while a thread is shown.
    package private(set) var composer: ComposerController?
    /// The thread's timeline model the composer came with, which the box's upload pill follows: the card the composer's
    /// sends count as uploads of (DESIGN.md 3.11.8). It is the composer's own, whatever the card's timeline shows at the
    /// moment a send is made, so a file sent from the box is always noted where the pill looks.
    package private(set) var composerTimeline: TimelineModel?
    package private(set) var content: ThreadCardContent?
    /// Feedback shown instead of rows until the root can be drawn.
    private let rootState = ThreadPanelState(inset: FabricMetric.messageMargin)
    /// Whether this thread is waiting for its root instead of showing its timeline.
    package var awaitsRoot: Bool { isViewLoaded && !rootState.isHidden }
    /// The room pane handles window actions, commands and prompts for both composers.
    package weak var pane: (any TimelineActionHandling & ComposerHost & ComposerPrompting)?
    /// The window the card is in, set by the window controller.
    package weak var hostWindow: NSWindow?
    /// Called when the close button is pressed or Escape is pressed with focus in the card.
    package var onClose: () -> Void = {}
    /// Called when ⋯ is pressed, with the button to anchor the root's menu to.
    package var onMore: (NSView) -> Void = { _ in }
    package var inlineEditor: InlineEditor? { timeline.activeEditor }
    /// Keeps the box's upload pill on the uploads sent from this card (DESIGN.md 3.11.8): its composer's files and Send
    /// as File on its rows, never the files the conversation's box sends into the thread.
    private let uploads: ComposerUploadsFollower

    package init(timeline: TimelineViewController, formatting: ComposerFormattingPreference = ComposerFormattingPreference()) {
        self.timeline = timeline
        composerSurface = ComposerSurfaceView(formatting: formatting, protectionInHeader: true)
        composerSurface.sideInset = ThreadCardTokens.composerInset
        uploads = ComposerUploadsFollower(surface: composerSurface, timeline: timeline)
        super.init()
        timeline.actions = self
        timeline.typing = { [weak self] event in self?.forwardTyping(event) ?? .notHandled }
        timeline.offerLatest = { [weak self] earlier, count in self?.header.offerLatest(onEarlierPage: earlier, newReplies: count) }
        header.onLatest = { [weak timeline] in timeline?.jumpToLatestRows(nil) }
    }

    /// The header, the timeline and the composer area.
    override package func loadView() {
        let container = ConversationDropView()
        addChild(timeline)
        container.addSubview(timeline.view)
        headerSlot.view = header
        headerSlot.preferredContentSize = NSSize(width: 0, height: ThreadCardHeader.height)
        composerSurface.replyPreview = { [weak self] event in
            self?.timeline.composerReplyPreview(to: event) ?? .waiting
        }
        timeline.mediaTileChanged = { [weak self] row in
            guard case .item(.event(let event)) = row else { return }
            self?.composerSurface.replyPreviewMayHaveChanged(event: event)
        }
        composerSurface.heightChanged = { [weak self] in
            self?.view.needsLayout = true
        }
        timeline.displayedChanged = { [weak self] in
            self?.followRoot()
            self?.composerSurface.replyPreviewMayHaveChanged()
            if let self, let composer = self.composer {
                self.timeline.refreshInlineEditor(for: composer)
            }
        }
        timeline.threadRootAboveViewport = { [weak self] above in
            guard let self, above != self.rootAboveViewport else { return }
            self.rootAboveViewport = above
            self.followRoot()
        }
        timeline.topInset = ThreadCardTokens.rowsTop
        container.addSubview(composerSurface)
        rootState.isHidden = true
        container.addSubview(rootState)
        composerSurface.overlayHost = container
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

    /// Escape closes the thread when the editor and transcript leave it unhandled.
    override package func cancelOperation(_ sender: Any?) {
        onClose()
    }

    /// Reserve the foot of the card for the editor, just like the conversation. A reply, a
    /// reaction or a newly measured image can change the transcript without moving Send.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        if awaitsRoot {
            setReplyInteraction(false)
            rootState.frame = bounds
            return
        }
        setReplyInteraction(composer != nil)
        guard composer != nil else {
            timeline.view.frame = bounds
            return
        }
        composerSurface.frame.size.width = bounds.width
        let height = composerSurface.accessoryHeight(cardHeight: bounds.height)
        let editor = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        let base = height + ThreadCardTokens.composerGap
        let rows = CGRect(x: 0, y: base, width: bounds.width, height: max(0, bounds.height - base))
        ComposerGrowth.place(composer: composerSurface, at: editor, transcript: timeline.view, at: rows)
    }

    /// Shows the thread of `content`: `model` (the thread's timeline) in the card's timeline, with `composer`, which
    /// belongs to the thread. An edit in place of the thread shown before leaves with it (kept when it holds typed
    /// changes, ended otherwise), and one kept for this thread comes back once its row shows.
    package func show(
        _ content: ThreadCardContent, root: TimelineItem?, model: TimelineModel, history: any PaginationRequesting, composer: ComposerController
    ) {
        loadViewIfNeeded()
        timeline.leaveInlineEdit()
        rootState.show(nil)
        rootState.isHidden = true
        timeline.view.isHidden = false
        self.content = content
        header.show(content)
        timeline.threadRoot = root
        timeline.show(model, history: history)
        self.composer = composer
        composerTimeline = model
        attach(composer, to: content)
        uploads.follow(model)
        view.setAccessibilityLabel(L10n.threadCardLabel(replies: self.content?.repliesWords ?? content.repliesWords))
        view.needsLayout = true
        timeline.refreshInlineEditor(for: composer)
    }

    /// Search can cover this card with the very same thread. Move its live
    /// editor, including unsaved text, files and Undo, instead of loading a copy.
    package func editorForPreview(of model: TimelineModel) -> ComposerController? {
        guard let composer, composer.draftKey == model.key, composerTimeline?.key == model.key else { return nil }
        composer.textView.breakUndoCoalescing()
        composerSurface.bind(nil)
        composer.showSends(in: model)
        return composer
    }

    /// The covering view has relinquished the text view. A card closed or
    /// changed in the meantime has no claim on the outgoing editor.
    package func resumeAfterPreview(_ editor: ComposerController) {
        guard composer === editor, let composerTimeline, let content else { return }
        editor.textView.breakUndoCoalescing()
        editor.endPreview()
        editor.showSends(in: composerTimeline)
        attach(editor, to: content)
        view.needsLayout = true
    }

    private func attach(_ composer: ComposerController, to content: ThreadCardContent) {
        composer.host = self
        composer.prompts = pane
        composer.window = hostWindow
        composer.textView.scrollTranscriptPage = { [weak timeline] direction in
            timeline?.scrollPage(direction) ?? false
        }
        composerSurface.bind(composer)
        composerSurface.show(subject: content.composerSubject)
    }

    /// Follow edits and removals in the displayed root. The reply preview already
    /// protects spoilers and handles encrypted messages and media.
    private func followRoot() {
        guard let content, let first = timeline.displayed.first, first.shownEvent == content.root else {
            header.showSubject("")
            return
        }
        let preview = rootAboveViewport ? ComposerReplyPreview(item: first, names: timeline.environment.textLayout.mentionNames) : nil
        header.showSubject(preview?.quote ?? "")
        guard let header = TimelineRowHeader.header(of: first.content) else { return }
        let words: String
        switch header.thread {
        case .root(let replies, _): words = RowInteractionsLayout.repliesText(replies)
        case .none: words = ""
        }
        guard words != content.repliesWords else { return }
        self.content = ThreadCardContent(
            room: content.room, root: content.root, roomName: content.roomName, kind: content.kind,
            notEncrypted: content.notEncrypted, repliesWords: words)
        view.setAccessibilityLabel(L10n.threadCardLabel(replies: words))
    }

    /// The editor's visibility and the card's file-drop target become reachable in the same frame.
    private func setReplyInteraction(_ enabled: Bool) {
        composerSurface.isHidden = !enabled
        if let card = view as? ConversationDropView {
            let target = enabled ? composerSurface : nil
            if card.dropSurface !== target {
                card.dropSurface = target
            }
        }
    }

    /// Shows the thread chrome while its root is read, with no message or composer actions.
    package func showRootPending() {
        loadViewIfNeeded()
        clear()
        header.showAwaitingRoot()
        timeline.view.isHidden = true
        composerSurface.isHidden = true
        rootState.isHidden = false
        view.setAccessibilityLabel(L10n.threadCardTitle())
        view.needsLayout = true
    }

    /// Adds the standard transcript skeleton after the opening has waited through C38's delay.
    package func showRootLoading() {
        let shapes = SkeletonView.transcriptRows(count: 1, leading: 0)
        let height = SkeletonView.transcriptHeight(count: 1)
        let view = SkeletonView(shapes: shapes, surface: .card, fade: .towardBottom, frame: CGRect(x: 0, y: 0, width: 0, height: height))
        view.clipsToBounds = true
        rootState.show(view) { _ in height }
    }

    /// Shows one reason for a failed read. Only recoverable failures supply a retry.
    package func showRootFailure(sentence: String, retry: StateAction?) {
        let line = makeInlineRetryNotice(sentence: sentence, retry: retry, appearance: DesignAppearance(view.effectiveAppearance))
        rootState.show(line) { line.height(forWidth: $0) }
    }

    /// Names the thread's room again to VoiceOver in the header and in the reply box: its facts were read after the card
    /// opened, or they changed.
    package func retitle(roomName: String, kind: ThreadRoomKind) {
        guard let content else {
            return
        }
        let renamed = ThreadCardContent(
            room: content.room, root: content.root, roomName: roomName, kind: kind, notEncrypted: content.notEncrypted,
            repliesWords: content.repliesWords)
        guard renamed != content else {
            return
        }
        self.content = renamed
        header.show(renamed)
        composerSurface.show(subject: renamed.composerSubject)
    }

    /// The room's facts were read again (its encryption may have changed, or the thread opened before they were read):
    /// the header and the reply's spoken label follow the room. Facts of another room are
    /// ignored.
    package func roomEncryptionChanged(notEncrypted: Bool, in room: RoomId) {
        guard let content, content.room == room, content.notEncrypted != notEncrypted else {
            return
        }
        let updated = ThreadCardContent(
            room: content.room, root: content.root, roomName: content.roomName, kind: content.kind, notEncrypted: notEncrypted,
            repliesWords: content.repliesWords)
        self.content = updated
        header.show(updated)
        composerSurface.show(subject: updated.composerSubject)
    }

    package func editInPlace(_ message: EditableMessage) {
        if let composer {
            timeline.editInPlace(message, from: composer, formatting: composerSurface.formatting)
        }
    }

    /// Takes the thread away: the timeline lets go of its model and the composer of its view; an edit with typed
    /// changes is kept for when the thread shows again.
    package func clear() {
        timeline.leaveInlineEdit()
        timeline.threadRoot = nil
        timeline.hide()
        uploads.follow(nil)
        composerSurface.bind(nil)
        composer = nil
        composerTimeline = nil
        content = nil
        rootState.show(nil)
        rootState.isHidden = true
        timeline.view.isHidden = false
    }

    /// A key typed while the card's timeline has focus: a key that types text moves focus into the thread's composer
    /// and lands there, as typing in the conversation's timeline lands in its composer.
    package func forwardTyping(_ event: NSEvent) -> TypingDisposition {
        guard !awaitsRoot, TypingForward.isTyping(event), let composer, hostWindow?.makeFirstResponder(composer.textView) == true else {
            return .notHandled
        }
        composer.textView.keyDown(with: event)
        return .handled
    }

    /// Moves keyboard focus into the thread's composer once it has its initial frame.
    package func focusComposer() {
        guard let composer else {
            return
        }
        hostWindow?.makeFirstResponder(composer.textView)
    }
}

extension ThreadCardController: TimelineActionHandling {
    /// A row action of the card's timeline: Reply and Reply in Thread answer within the thread in the card's composer,
    /// Edit loads the message there; the rest go to the window.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem, in key: TimelineKey) {
        guard let composer, let content, let event = item.shownEvent else {
            pane?.perform(action, on: item, in: key)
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
            editInPlace(EditableMessage(message))
        default:
            pane?.perform(action, on: item, in: key)
        }
    }

    package func openRow(_ item: TimelineItem, in timeline: TimelineKey) {
        perform(.open, on: item, in: timeline)
    }

    /// Relays an interaction of a card row to the window.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, in key: TimelineKey, anchor: NSView?) {
        pane?.interact(interaction, on: item, in: key, anchor: anchor)
    }

    /// Relays a link activation of a card row to the window.
    package func open(_ target: RegionTarget, in key: TimelineKey) {
        pane?.open(target, in: key)
    }
}

/// What the thread card shows: the thread's room and root, and the room's name and kind for the header's VoiceOver
/// value and the reply box.
nonisolated package struct ThreadCardContent: Sendable, Equatable {
    package let room: RoomId
    package let root: EventId
    package let roomName: String
    /// Whether the room is a channel (a number sign), a private one (a lock), a one-to-one conversation (no glyph), or
    /// not known yet (no glyph).
    package let kind: ThreadRoomKind
    /// Whether the room has no `m.room.encryption`, read from the same state as the conversation header's badge, so the
    /// reply box says "(not encrypted)" exactly when the conversation's box does.
    package let notEncrypted: Bool
    /// The reply count's words ("4 replies"), for the card's VoiceOver label.
    package let repliesWords: String

    /// Content from its parts.
    package init(room: RoomId, root: EventId, roomName: String, kind: ThreadRoomKind, notEncrypted: Bool, repliesWords: String) {
        self.room = room
        self.root = root
        self.roomName = roomName
        self.kind = kind
        self.notEncrypted = notEncrypted
        self.repliesWords = repliesWords
    }

    /// The reply box's subject: the room's name, its glyph (none for a one-to-one conversation or a room not known yet)
    /// and whether it lacks encryption.
    package var composerSubject: ComposerSubject {
        let glyph: ComposerRoomGlyph? =
            switch kind {
            case .channel: .number
            case .privateRoom: .privateRoom
            case .directMessage, .unknown: nil
            }
        return ComposerSubject(name: roomName, glyph: glyph, notEncrypted: notEncrypted)
    }
}

/// The kind of the thread's room, as the conversation header shows it.
nonisolated package enum ThreadRoomKind: Sendable, Hashable {
    /// A public room: `number`.
    case channel
    /// A private room that requires an invitation or join request.
    case privateRoom
    /// A one-to-one conversation: the person's name alone, as Slack never puts a padlock on a DM.
    case directMessage
    /// A room whose facts are not read yet: no glyph until they are.
    case unknown
}

extension ThreadCardController: ComposerHost {
    /// Up in an empty composer: the thread's newest own message.
    package func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        timeline.newestOwnMessage
    }

    /// A slash command goes to the window.
    package func composer(_ composer: ComposerController, perform action: SlashAction) {
        pane?.composer(composer, perform: action)
    }

    /// Escape with nothing to cancel gives focus to the card's timeline.
    package func composerReturnFocus(_ composer: ComposerController) {
        hostWindow?.makeFirstResponder(timeline.table)
    }

    /// Tab moves along the window's key-view loop.
    package func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        pane?.composer(composer, moveFocus: direction)
    }

    /// Pasted text sent as a file goes to the window, placed in the thread.
    package func composer(_ composer: ComposerController, sendAsFile text: String) {
        pane?.composer(composer, sendAsFile: text)
    }

    /// Attachment chips changed.
    package func composerAttachmentsChanged(_ composer: ComposerController) {
        view.needsLayout = true
    }

    /// Attachments go to the window, placed in the thread.
    package func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        pane?.composer(composer, sendAttachments: attachments, placement: placement)
    }

    /// A guest reached for an upload.
    package func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        pane?.composer(composer, needsFullAccountFor: action)
    }

    /// Up in the card's empty box: the reply is edited in place in the card.
    package func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {
        editInPlace(message)
    }
}
