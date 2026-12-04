package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricTextLayout
internal import FabricStrings

/// The thread card (DESIGN.md C54, Slack's thread pane): a second card beside the conversation, holding one thread: its
/// header (Slack's title row: "Thread", the room's name after it, ⋮ and close) for the right card's header slot, the root and every
/// reply in a timeline of their own, and a composer that belongs to the thread (`ComposerModel(timeline: .thread(root:))`), so everything typed there
/// goes into the thread. Nothing dims: both cards stay live.
///
/// Rows of the card act on the card's composer: Reply answers within the thread (an `m.thread` relation with
/// `m.in_reply_to` naming the message, `is_falling_back` false) and Edit loads the message here; every other action and
/// interaction goes to the window's handler (`fallback`), which treats them as it treats the conversation's.
///
/// ```swift
/// let card = ThreadCardController(makeTimeline: { actions, typing in TimelineViewController(environment: environment(actions, typing)) })
/// let content = ThreadCardContent(room: room, root: root, roomName: name, kind: .channel, notEncrypted: false, repliesWords: words)
/// card.show(content, root: nil, model: model, history: pagination, composer: composer)
/// ```
package final class ThreadCardController: NSViewController {
    /// The card's timeline.
    package let timeline: TimelineViewController
    /// The header.
    package let header = ThreadCardHeader()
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
    /// What the card shows.
    package private(set) var content: ThreadCardContent?
    /// Feedback shown instead of rows until the root can be drawn.
    private let rootState = ThreadPanelState(inset: FabricMetric[.messageMargin])
    /// Delayed placeholders beneath the held root while the reply rows are getting their first layout.
    private let replyState = ThreadPanelState(inset: FabricMetric[.messageMargin])
    /// The count reported by the root while its initial replies are still being prepared.
    private var preparingReplies = 0
    /// The delay before the waiting reply viewport shows its placeholders.
    private let replyDelay = ModelTasks()
    /// Whether a caller asked to focus the composer as soon as it has a real frame.
    private var wantsReplyFocus = false
    /// Where focus was when opening asked for it, so revealing the editor cannot take focus back from another control.
    private weak var replyFocusOrigin: NSResponder?
    /// Whether this thread is waiting for its root instead of showing its timeline.
    package var awaitsRoot: Bool { isViewLoaded && !rootState.isHidden }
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
    /// The reply edited in place in the card, if any (DESIGN.md C61).
    package private(set) var inlineEditor: InlineEditor?
    /// Edits with typed changes kept while their thread is not shown, so opening another thread or closing the card
    /// never throws them away.
    package let parkedEdits = ParkedInlineEdits()
    /// Keeps the box's upload pill on the uploads sent from this card (DESIGN.md 3.11.8): its composer's files and Send
    /// as File on its rows, never the files the conversation's box sends into the thread.
    private let uploads: ComposerUploadsFollower

    /// A card whose timeline `makeTimeline` builds over the action handler and the typing handler it is given: keys
    /// typed while the card's timeline has focus go to the card's composer, never the conversation's. Its box and edits
    /// follow `formatting`, the window's one formatting bar choice.
    package init(
        formatting: ComposerFormattingPreference = ComposerFormattingPreference(),
        makeTimeline: (_ actions: any TimelineActionHandling, _ typing: @escaping (NSEvent) -> TypingDisposition) -> TimelineViewController
    ) {
        let relay = ThreadActionRelay()
        self.relay = relay
        composerSurface = ComposerSurfaceView(formatting: formatting)
        timeline = makeTimeline(relay) { [weak relay] event in
            relay?.card?.forwardTyping(event) ?? .notHandled
        }
        uploads = ComposerUploadsFollower(surface: composerSurface, timeline: timeline)
        super.init(nibName: nil, bundle: nil)
        relay.card = self
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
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
            self?.composerSurface.replyPreviewMayHaveChanged()
            self?.view.needsLayout = true
            self?.inlineEditRowsChanged()
        }
        timeline.rowHeightsChanged = { [weak self] in
            self?.view.needsLayout = true
        }
        timeline.fitViewportToRows = { [weak self] in
            self?.layoutTimelineAndComposer()
        }
        timeline.firstRowsShown = { [weak self] in
            self?.showPreparedReplyEditor()
        }
        container.addSubview(composerSurface)
        replyState.isHidden = true
        container.addSubview(replyState)
        rootState.isHidden = true
        container.addSubview(rootState)
        composerSurface.overlayHost = container
        header.onClose = { [weak self] in
            self?.onClose()
        }
        header.onMore = { [weak self] anchor in
            self?.onMore(anchor)
        }
        header.onShowRoot = { [weak self] in
            self?.showRootInConversation()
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

    /// Frames the timeline at the top and the message box under it. As in Slack's thread pane, the box follows the last
    /// reply while the thread is shorter than the card, and rests at the card's foot once the replies fill it. The
    /// timeline is told the height its first screen may take. The root can show while this screen is prepared, so the
    /// editor first appears beneath measured replies and the placeholder occupies their part of the viewport (ES-B20).
    override package func viewDidLayout() {
        super.viewDidLayout()
        layoutTimelineAndComposer()
    }

    /// Fits the card to the timeline's row heights and the composer's measured height.
    private func layoutTimelineAndComposer() {
        let bounds = view.bounds
        if awaitsRoot {
            setReplyInteraction(false)
            rootState.frame = bounds
            return
        }
        guard composer != nil else {
            setReplyInteraction(false)
            timeline.firstScreenHeight = bounds.height
            timeline.view.frame = bounds
            return
        }
        composerSurface.frame.size.width = bounds.width
        let height = composerSurface.accessoryHeight(cardHeight: bounds.height)
        let placement = ThreadReplyPlacement(
            size: bounds.size, editorHeight: height, gap: ComposerLayout.listGap, rowsHeight: Self.rowsHeight(of: timeline), preparing: preparingReplies > 0)
        let timelineChanged = timeline.view.frame != placement.transcript
        timeline.firstScreenHeight = placement.capacity
        setReplyInteraction(placement.showsEditor)
        replyState.frame = placement.placeholder
        ComposerGrowth.place(
            composer: composerSurface, at: placement.editor, transcript: timeline.view, at: placement.transcript)
        if timelineChanged {
            timeline.view.needsLayout = true
            timeline.view.layoutSubtreeIfNeeded()
        }
    }

    /// The height the timeline's rows take, their scroll view's top inset included; zero before any row shows.
    private static func rowsHeight(of timeline: TimelineViewController) -> CGFloat {
        let table = timeline.table
        let count = table.numberOfRows
        guard count > 0 else {
            return 0
        }
        return table.rect(ofRow: count - 1).maxY + (table.enclosingScrollView?.contentInsets.top ?? 0)
    }

    /// Shows the thread of `content`: `model` (the thread's timeline) in the card's timeline, with `composer`, which
    /// belongs to the thread. An edit in place of the thread shown before leaves with it (kept when it holds typed
    /// changes, ended otherwise), and one kept for this thread comes back once its row shows.
    package func show(
        _ content: ThreadCardContent, root: TimelineItem?, model: TimelineModel, history: any PaginationRequesting, composer: ComposerController
    ) {
        loadViewIfNeeded()
        leaveInlineEdit()
        rootState.show(nil)
        rootState.isHidden = true
        timeline.view.isHidden = false
        self.content = content
        header.show(content)
        prepareReplyEditor(for: root, in: model)
        timeline.threadRoot = root
        timeline.show(model, history: history)
        self.composer = composer
        composerTimeline = model
        composer.host = relay
        composer.prompts = composerPrompts
        composer.window = hostWindow
        composer.textView.scrollTranscriptPage = { [weak timeline] direction in
            timeline?.scrollPage(direction) ?? false
        }
        composerSurface.bind(composer)
        composerSurface.show(subject: content.composerSubject)
        uploads.follow(model)
        view.setAccessibilityLabel(L10n.threadCardLabel(replies: content.repliesWords))
        view.needsLayout = true
        restoreParkedEdit()
    }

    /// A root with known replies can show at once. The editor waits for their first measured screen.
    private func prepareReplyEditor(for root: TimelineItem?, in model: TimelineModel) {
        clearReplyPreparation()
        let count = Self.expectedReplies(in: root)
        guard count > 0 else {
            setReplyInteraction(true)
            return
        }
        preparingReplies = count
        setReplyInteraction(false)
        guard let time = timeline.environment.animationTime else {
            return
        }
        let clock = OpenedClock.continuous(of: time)
        let modelID = ObjectIdentifier(model)
        replyDelay.spawn(tracked: time.activity, "thread.replySkeleton") { [weak self] in
            guard (try? await clock.sleep(for: MotionToken.loadingDelay.duration)) != nil,
                let self, self.composerTimeline.map(ObjectIdentifier.init) == modelID, self.preparingReplies > 0
            else {
                return
            }
            self.showReplySkeleton()
        }
    }

    /// Counts the first screen's known or server-advertised replies without parsing the visible count label.
    package static func expectedReplies(in root: TimelineItem?) -> Int {
        guard let root, let header = TimelineRowHeader.header(of: root.content), case .root(let count, _) = header.thread else {
            return 0
        }
        switch count {
        case .exact(let count): return Int(clamping: count)
        case .approximate(atLeast: let count): return max(1, Int(clamping: count))
        }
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

    /// Reveals only the number of placeholder rows that can fit under the held root, after the C38 delay.
    private func showReplySkeleton() {
        layoutTimelineAndComposer()
        let pitch = SkeletonView.transcriptBlock + SkeletonView.transcriptRowGap
        let fits = max(1, Int((replyState.bounds.height / pitch).rounded(.up)))
        let count = min(preparingReplies, fits)
        let height = SkeletonView.transcriptHeight(count: count)
        let shapes = SkeletonView.transcriptRows(count: count, leading: 0)
        let skeleton = SkeletonView(shapes: shapes, surface: .card, fade: .towardBottom, frame: CGRect(origin: .zero, size: .zero))
        skeleton.clipsToBounds = true
        replyState.show(skeleton) { _ in height }
        replyState.isHidden = false
    }

    /// Supplies a real frame before granting focus. A user who moved focus meanwhile keeps it.
    private func showPreparedReplyEditor() {
        guard preparingReplies > 0 else {
            return
        }
        let shouldFocus = wantsReplyFocus && hostWindow?.firstResponder === replyFocusOrigin
        clearReplyPreparation()
        layoutTimelineAndComposer()
        if shouldFocus {
            focusComposer()
        }
    }

    /// Forget the previous thread's delay, placeholder and unfulfilled focus request together.
    private func clearReplyPreparation() {
        preparingReplies = 0
        replyDelay.cancelAll()
        wantsReplyFocus = false
        replyFocusOrigin = nil
        replyState.show(nil)
        replyState.isHidden = true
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

    /// Names the thread's room again in the header and the reply box: its facts were read after the card opened, or
    /// they changed.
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
    /// the reply box's "(not encrypted)" follows the room, as the conversation's box does. Facts of another room are
    /// ignored.
    package func roomEncryptionChanged(notEncrypted: Bool, in room: RoomId) {
        guard let content, content.room == room, content.notEncrypted != notEncrypted else {
            return
        }
        let updated = ThreadCardContent(
            room: content.room, root: content.root, roomName: content.roomName, kind: content.kind, notEncrypted: notEncrypted,
            repliesWords: content.repliesWords)
        self.content = updated
        composerSurface.show(subject: updated.composerSubject)
    }

    /// Edits `message` in place in its row of the card (DESIGN.md C61), with focus in the editor; the card's box keeps
    /// its draft and stays live. An edit already open ends first, with nothing saved.
    package func editInPlace(_ message: EditableMessage) {
        guard let composer, let key = timeline.model?.key, key.room == composer.model.room else {
            return
        }
        if let current = inlineEditor, current.timeline == key, current.message.event == message.event {
            hostWindow?.makeFirstResponder(current.composer.textView)
            return
        }
        endInlineEdit()
        let editor = InlineEditor(message: message, from: composer, formatting: composerSurface.formatting, in: key)
        guard install(editor) else {
            editor.close()
            return
        }
        editor.view.focusNewEdit(in: hostWindow)
    }

    /// Shows `editor` in its reply's row and follows it until it ends; whether the row is shown.
    private func install(_ editor: InlineEditor) -> Bool {
        guard timeline.showInlineEditor(editor.view, for: editor.message.event) else {
            return false
        }
        inlineEditor = editor
        editor.composer.window = hostWindow
        editor.onEnd = { [weak self, weak editor] in
            guard let self, let editor, self.inlineEditor === editor else {
                return
            }
            self.endInlineEdit()
            self.focusComposer()
        }
        editor.onHeightChanged = { [weak self] in
            self?.timeline.inlineEditorHeightChanged()
            self?.view.needsLayout = true
        }
        editor.onDeleteRequested = { [weak self] event in
            guard let self, let model = self.timeline.model, let item = TimelineItem.row(.item(.event(event)), in: self.timeline.displayed) else {
                return
            }
            self.fallback?.perform(.delete, on: item, in: model.key)
        }
        return true
    }

    /// Takes the edit in place away, if one is open, with its suggestions panel; a saved edit's editor stays over its row
    /// until the row shows the save.
    private func endInlineEdit() {
        guard let editor = inlineEditor else {
            return
        }
        inlineEditor = nil
        editor.close()
        if editor.saved {
            timeline.hideInlineEditorOnceSaved()
        } else {
            timeline.hideInlineEditor()
        }
    }

    /// The edit leaves with its thread: kept when it holds typed changes, ended otherwise.
    private func leaveInlineEdit() {
        guard let editor = inlineEditor, editor.hasChanges else {
            endInlineEdit()
            return
        }
        inlineEditor = nil
        timeline.hideInlineEditor()
        parkedEdits.park(editor)
    }

    /// The rows changed: an edit of a reply that went away ends, and an edit kept for the shown thread comes back once
    /// its row shows.
    private func inlineEditRowsChanged() {
        if inlineEditor != nil, timeline.inlineEditedMessageIsGone {
            endInlineEdit()
        }
        restoreParkedEdit()
    }

    /// Shows the edit kept for the shown thread again, beside its composer, once its row shows.
    private func restoreParkedEdit() {
        guard inlineEditor == nil, let composer, let key = timeline.model?.key, let editor = parkedEdits.take(at: key, for: composer, in: timeline.displayed) else {
            return
        }
        if !install(editor) {
            editor.close()
        }
    }

    /// Takes the thread away: the timeline lets go of its model and the composer of its view; an edit with typed
    /// changes is kept for when the thread shows again.
    package func clear() {
        leaveInlineEdit()
        clearReplyPreparation()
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
        guard preparingReplies == 0, TypingForward.isTyping(event), let composer, hostWindow?.makeFirstResponder(composer.textView) == true else {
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
        if preparingReplies > 0 {
            wantsReplyFocus = true
            replyFocusOrigin = hostWindow?.firstResponder
        } else {
            hostWindow?.makeFirstResponder(composer.textView)
        }
    }

    /// A row action of the card's timeline: Reply and Reply in Thread answer within the thread in the card's composer,
    /// Edit loads the message there; the rest go to the window.
    fileprivate func perform(_ action: TimelineRowAction, on item: TimelineItem, in key: TimelineKey) {
        guard let composer, let content, let event = item.shownEvent else {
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
            editInPlace(EditableMessage(message))
        case .react, .copy, .copyLink, .forward, .pin, .unpin, .delete, .viewSource, .report, .loadMissing, .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore, .contactAdministrator, .contactServerSupport,
            .reviewDevices, .sendAnyway, .deleteUnsent, .showMessage, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
            .saveToFile, .cancelUpload, .dismissNotice, .open, .openInMaps, .endPoll,
            .viewReactions, .pollDetails, .markUnreadFromHere:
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

    /// The header's room name was clicked (C54): the window shows the thread's root in the conversation card, through
    /// the same path as a link to that message, so the conversation scrolls to it.
    package func showRootInConversation() {
        guard let content, let key = timeline.model?.key else {
            return
        }
        fallback?.open(.mention(.event(.id(content.room), content.root, via: []), action: nil), in: key)
    }

    /// Relays a composer host call the card does not answer itself.
    fileprivate var host: (any ComposerHost)? {
        composerHost
    }
}

/// What the thread card shows: the thread's room and root, and the room's name and kind for the header's room after
/// "Thread" and the reply box.
nonisolated package struct ThreadCardContent: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The thread's root.
    package let root: EventId
    /// The room's name.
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

    /// Return or Space on a selected picture, video or file: the row's Open, which the window takes (the media viewer for
    /// a picture or a video, DESIGN.md C71), as a click on it does.
    func openRow(_ item: TimelineItem, in timeline: TimelineKey) {
        card?.perform(.open, on: item, in: timeline)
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

    /// Up in the card's empty box: the reply is edited in place in the card.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {
        card?.editInPlace(message)
    }
}
