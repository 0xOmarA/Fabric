package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricRichText
package import FabricSync
package import FabricTextLayout
package import FabricUI

/// The content pane of the main window (ES 1.8.2): the banner area on top (one banner at a time, highest severity
/// first), the shown room's timeline, and its composer at the bottom, or a status line when no room is shown or the
/// account's store cannot be read (C81: a visible state, never an empty or memory-only UI).
///
/// It is the timeline's action handler and the composer's host and prompter for whichever room is shown; the account
/// session gives it each room's composer and timeline model.
///
/// ```swift
/// let pane = RoomPaneController(timeline: timeline)
/// pane.showRoom(composer: composer)
/// ```
package final class RoomPaneController: NSViewController {
    /// The height of a bar in the composer's place, before the composer's surface sizes it.
    package static let composerHeight: CGFloat = 44

    /// The window's timeline controller.
    package let timeline: TimelineViewController
    /// What the pane shows.
    package private(set) var content = PaneContent.status("")
    /// The banner shown above the timeline, if any.
    private var banner: NSView?
    /// The composer's surface at the card's foot: the shown room's composer, or the bar in its place ([C55], [C60]).
    package let composerSurface = ComposerSurfaceView()
    /// The status line shown instead of a room.
    private let status = NSTextField(wrappingLabelWithString: "")
    /// Holds everything the pane draws (the banner, the transcript, the notice, the composer or its bar, the status
    /// line), filling the pane; the locked account's state hides it whole (`LockedAccountSlots`), so a room shown while
    /// the lock holds stays out of sight, and the pane never hides it itself.
    package let body = NSView()
    /// The bar shown in the composer's place while the account cannot send in the shown room (an invite, a left room).
    package private(set) var standingBar: RoomStandingBar?
    /// What the shown room's bottom area shows.
    package private(set) var standing = PaneStanding.composer
    /// The window the pane is in, set by the window controller (a view's own `window` is an unowned reference).
    package weak var hostWindow: NSWindow?
    /// Opens destinations a link or pill names.
    package var navigate: (LinkResolution) -> Void = { _ in }
    /// Reacts to an event (the window asks which reaction, then sends it).
    package var react: (EventId, TimelineKey) -> Void = { _, _ in }
    /// A row's reactions, replies bar or reply context asked for something (DESIGN.md C49 to C54).
    package var interaction: (RowInteraction, TimelineItem, TimelineKey, NSView?) -> Void = { _, _, _, _ in }
    /// Opens the thread of a root in the thread card with focus in its composer (DESIGN.md C54).
    package var openThread: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Deletes an own event (the window asks first, then redacts it).
    package var delete: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Shows an event's source (the window reads it from the store and opens it in a window).
    package var showSource: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Try Again on an unsent message: the window sends it again with its transaction ID (DESIGN 3.12.3).
    package var retryOutgoing: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Delete Message on an unsent message: the window drops it and its echo (DESIGN 3.12.3).
    package var discardOutgoing: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Opens a media row in its viewer (the window fetches the original through the account's repository).
    package var openMedia: (MediaItem, TimelineKey) -> Void = { _, _ in }
    /// Sends files as media messages of the shown room (the composer's chips, pasted text sent as a file), placed in its
    /// thread or as a reply as the composer's placement says.
    package var sendFiles: ([FileToSend], MessagePlacement) -> Void = { _, _ in }
    /// Send as File on a message too long to send as text: the window sends the file where the message was going and
    /// drops the message only once the file's send is recorded, so a file that cannot be sent keeps the text (DESIGN
    /// 3.12.3).
    package var sendAsFile: (FileToSend, MessagePlacement, TransactionId, TimelineKey) -> Void = { _, _, _, _ in }
    /// Review Devices… on a message the trust policy holds back: the window shows the person whose changed identity
    /// holds it, so the user can verify them (DESIGN 3.12.2, C69).
    package var reviewDevices: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Send Anyway on a message the trust policy holds back: the window accepts the changed identities holding it, which
    /// sends it (DESIGN 3.12.2, EI 1.18).
    package var sendAnyway: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Carries out a composer's room command (`/invite`, `/topic`, `/join`, `/leave`, `/ban`, `/kick`, `/myroomnick`; ES 1.8.6
    /// rule 10) for the room that composer writes to: the composer has already emptied itself, so the window does it.
    package var slashCommand: (SlashAction, RoomId) -> Void = { _, _ in }
    /// Explains that an action needs a full account (ES 1.4.7's explanation sheet).
    package var needsFullAccount: (AccountAction) -> Void = { _ in }
    /// Where Copy and Copy Link write: the general pasteboard; tests give a pasteboard of their own.
    package var pasteboard = NSPasteboard.general
    /// The `via` servers of a link to a room of the shown account (spec appendices, "Routing"): the window reads them
    /// from the account's store through `RoomLinks.permalinkServers(of:)`.
    package var permalinkServers: @MainActor (RoomId) async -> [ServerName] = { _ in [] }
    /// The Copy Link reads still running.
    private let linkReads = ModelTasks()
    /// The re-reads of the shown timeline's echoes for the composer's upload row.
    private let uploadReads = ModelTasks()
    /// The timeline model whose echoes the upload row follows.
    private weak var uploadsFollowed: TimelineModel?
    /// The call capsule over the bottom trailing corner of the card while the call window is hidden (DESIGN.md 3.25.2).
    package private(set) var callCapsule: CallCapsuleView?
    /// What the call capsule shows.
    private var capsuleContent: CallCapsuleContent?
    /// The message edited in place in the conversation, if any (DESIGN.md C61).
    package private(set) var inlineEditor: InlineEditor?

    /// A pane over the window's timeline controller.
    package init(timeline: TimelineViewController) {
        self.timeline = timeline
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The composer of the shown room, if a room is shown.
    package var composer: ComposerController? {
        guard case .room(let composer) = content else {
            return nil
        }
        return composer
    }

    /// Builds the views: the body, and in it the timeline, the composer area and the status line.
    package override func loadView() {
        let container = NSView()
        body.autoresizingMask = [.width, .height]
        container.addSubview(body)
        timeline.table.target = self
        timeline.table.doubleAction = #selector(openClickedRow(_:))
        addChild(timeline)
        body.addSubview(timeline.view)
        composerSurface.replyPreview = { [weak self] event in
            ComposerReplyPreview.of(event, in: self?.timeline.displayed ?? [])
        }
        timeline.displayedChanged = { [weak self] in
            guard let self else {
                return
            }
            if self.uploadsFollowed !== self.timeline.model {
                self.followUploads()
            }
            self.composerSurface.replyPreviewMayHaveChanged()
        }
        composerSurface.heightChanged = { [weak self] in
            self?.viewIfLoaded?.needsLayout = true
        }
        body.addSubview(composerSurface)
        status.alignment = .center
        status.font = FabricFont.font(.emptyTitle)
        status.textColor = FabricColor.color(.metaText)
        status.setAccessibilityRole(.staticText)
        body.addSubview(status)
        view = container
        apply(content)
    }

    /// Frames the body, and in it the banner, the timeline, the composer's surface and the status line; and the call
    /// capsule over them: the list ends 10 pt above the composer's glass (DESIGN.md 3.11.1).
    package override func viewDidLayout() {
        super.viewDidLayout()
        body.frame = view.bounds
        let bounds = body.bounds
        var top = bounds.height
        if let banner {
            let height = max(banner.fittingSize.height, 28)
            banner.frame = NSRect(x: 0, y: top - height, width: bounds.width, height: height)
            top -= height
        }
        switch content {
        case .room:
            composerSurface.frame.size.width = bounds.width
            let accessory = composerSurface.accessoryHeight(cardHeight: bounds.height)
            composerSurface.frame = NSRect(x: 0, y: 0, width: bounds.width, height: accessory)
            let listBottom = accessory + ComposerLayout.listGap
            timeline.view.frame = NSRect(x: 0, y: listBottom, width: bounds.width, height: max(top - listBottom, 0))
            status.frame = .zero
        case .status:
            timeline.view.frame = .zero
            composerSurface.frame = .zero
            status.frame = NSRect(x: 24, y: bounds.height / 2 - 20, width: max(bounds.width - 48, 0), height: 40)
        }
        callCapsule?.frame = CallCapsuleView.frame(in: bounds, accessoryTop: accessoryTop)
    }

    /// Gives the composer's upload row the own uploads sent from this card, and again at their next change (DESIGN.md
    /// 3.11.8: the row stays while any upload from the card runs): the shown timeline's uploading echoes and those the
    /// composer sent into a thread (Reply in Thread). It reads the model's uploads rather than the rows the table shows,
    /// which leave them out while the window is away from the live end (scrolled far back, a search result, a permalink).
    private func followUploads() {
        guard let model = timeline.model else {
            uploadsFollowed = nil
            composerSurface.uploads = nil
            return
        }
        uploadsFollowed = model
        let echoes = withObservationTracking {
            model.cardUploads
        } onChange: { [weak self, weak model] in
            MainActor.assumeIsolated {
                self?.uploadReads.onNextTurn { [weak self, weak model] in
                    guard let self, let model, self.uploadsFollowed === model else {
                        return
                    }
                    self.followUploads()
                }
            }
        }
        composerSurface.uploads = ComposerUploads(items: echoes)
    }

    /// Shows a room: its composer below the window's timeline (the session has already shown the room's model there),
    /// and `bar` for when the account cannot send there, shown once its standing says so.
    package func showRoom(composer: ComposerController, bar: RoomStandingBar) {
        composer.host = self
        composer.prompts = self
        composer.window = hostWindow
        standingBar?.removeFromSuperview()
        standingBar = bar
        standing = .composer
        bar.isHidden = true
        composerSurface.showReplacement(nil)
        apply(.room(composer))
    }

    /// Shows the composer or the standing bar of the shown room.
    package func showStanding(_ standing: PaneStanding) {
        self.standing = standing
        let showsBar: Bool
        switch standing {
        case .composer:
            showsBar = false
        case .bar(let content):
            standingBar?.show(content)
            showsBar = true
        }
        standingBar?.isHidden = !showsBar
        composerSurface.showReplacement(showsBar ? standingBar : nil)
        if isViewLoaded {
            view.needsLayout = true
        }
    }

    /// Shows `text` instead of a room.
    package func showStatus(_ text: String) {
        timeline.hide()
        apply(.status(text))
    }

    /// Shows the call capsule for `content`, its presses going to `onPress`, or takes it away with `nil`: 16 pt from the
    /// card's trailing edge, 8 pt above the composer or the bar in its place (16 pt above the card's bottom edge without
    /// one), with 44 pt kept free under the newest message while it shows, so no row lies under it.
    package func showCallCapsule(_ content: CallCapsuleContent?, onPress: @escaping (CallControl) -> Void) {
        guard content != capsuleContent else {
            return
        }
        capsuleContent = content
        guard let content else {
            callCapsule?.removeFromSuperview()
            callCapsule = nil
            timeline.bottomInset = 0
            return
        }
        if let callCapsule {
            callCapsule.show(name: content.name, face: content.face, microphone: content.microphone, held: content.held, duration: content.duration)
        } else {
            let capsule = CallCapsuleView(
                name: content.name, face: content.face, microphone: content.microphone, held: content.held, duration: content.duration, onPress: onPress)
            callCapsule = capsule
            view.addSubview(capsule)
        }
        timeline.bottomInset = CallCapsuleView.listInset
        view.needsLayout = true
    }

    /// The top of the composer's surface (the composer, or the bar in its place) in the pane's coordinates, once laid
    /// out; nil while the pane shows a status.
    private var accessoryTop: CGFloat? {
        switch content {
        case .room:
            return composerSurface.frame.maxY
        case .status:
            return nil
        }
    }

    /// Shows `view` as the banner above the timeline, or removes the banner.
    package func showBanner(_ view: NSView?) {
        banner?.removeFromSuperview()
        banner = view
        if let view {
            body.addSubview(view)
        }
        self.view.needsLayout = true
    }

    /// Puts `content` on screen; an edit in place of the room shown before ends with nothing saved.
    private func apply(_ content: PaneContent) {
        endInlineEdit()
        self.content = content
        guard isViewLoaded else {
            return
        }
        switch content {
        case .room(let composer):
            composerSurface.bind(composer)
            composerSurface.showReplacement(standingBar.flatMap { $0.isHidden ? nil : $0 })
            timeline.view.isHidden = false
            composerSurface.isHidden = false
            status.isHidden = true
        case .status(let text):
            standingBar?.removeFromSuperview()
            standingBar = nil
            standing = .composer
            status.stringValue = text
            status.setAccessibilityLabel(text)
            composerSurface.showReplacement(nil)
            composerSurface.bind(nil)
            timeline.view.isHidden = true
            composerSurface.isHidden = true
            status.isHidden = false
        }
        view.needsLayout = true
    }
}

/// The timeline's row actions and link activations.
extension RoomPaneController: TimelineActionHandling {
    /// A double click on a media row opens it in its viewer.
    @objc package func openClickedRow(_ sender: Any?) {
        let row = timeline.table.clickedRow
        guard let model = timeline.model, timeline.displayed.indices.contains(row) else {
            return
        }
        openRow(timeline.displayed[row], in: model.key)
    }

    /// Opens `item` of `timeline` when it is media; other rows have nothing to open.
    package func openRow(_ item: TimelineItem, in timeline: TimelineKey) {
        guard case .media(let media) = item.content else {
            return
        }
        openMedia(media, timeline)
    }

    /// Reply and Reply in Thread go to the composer, Reply in Thread as `ThreadReplyRule` says for the row's timeline (a
    /// new thread from the main timeline, a reply within the thread in a thread's view); Edit loads the message into it;
    /// Copy puts the message's text on the pasteboard and Copy Link the event's matrix.to link; React, Delete and View
    /// Source go to the window, which asks or reads the store first; Load Missing goes back to the timeline, which loads
    /// a gap's history itself.
    ///
    /// A row the window does not draw takes no action: under a locked account's page (DESIGN.md 3.20.6) the timeline
    /// keeps its rows and its selection, and a reply begun or a reaction chosen there would be queued from the locked
    /// page and sent once the lock lifts.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        guard !self.timeline.view.isHiddenOrHasHiddenAncestor else {
            return
        }
        switch action {
        case .loadMissing:
            self.timeline.perform(.loadMissing, on: item)
            return
        case .copy:
            copyText(of: item)
            return
        case .tryAgain, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices, .sendAnyway, .deleteUnsent:
            fix(action, on: item, in: timeline)
            return
        case .reply, .replyInThread, .edit, .copyLink, .react, .delete, .viewSource:
            break
        }
        guard case .item(let identity) = item.id, case .event(let event) = identity else {
            return
        }
        switch action {
        case .reply:
            composer?.beginReply(to: event, thread: timeline.thread)
            focusComposer()
        case .replyInThread:
            switch TimelineRowAction.threadReply(on: item, in: timeline.thread) {
            case .withheld: return
            case .newThread(let root): openThread(root, timeline)
            case .withinThread(let root, let target):
                composer?.beginReply(to: target, thread: .thread(root: root))
                focusComposer()
            }
        case .edit:
            guard case .message(let message) = item.content, message.header.authorship == .own else {
                return
            }
            editInPlace(EditableMessage(event: event, document: message.document, mentions: message.mentions))
        case .copyLink:
            copyLink(to: event, in: timeline.room)
        case .react:
            react(event, timeline)
        case .delete:
            delete(event, timeline)
        case .viewSource:
            showSource(event, timeline)
        case .copy, .loadMissing, .tryAgain, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices, .sendAnyway, .deleteUnsent:
            break
        }
    }

    /// A fix of an unsent message (DESIGN 3.12.2, 3.12.3), acting on its transaction: Try Again sends it again, Delete
    /// Message drops it, Send as File sends its text as a text file in its timeline and drops the message, Learn More
    /// and Contact Administrator open the page or address the server's refusal named, and on a message the trust policy
    /// holds back Review Devices… shows the person holding it and Send Anyway accepts their changed identity.
    private func fix(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        guard case .outgoing(let echo) = item.content else {
            return
        }
        switch action {
        case .tryAgain:
            retryOutgoing(echo.transaction, timeline)
        case .deleteUnsent:
            discardOutgoing(echo.transaction, timeline)
        case .sendAsFile:
            guard let bytes = SendingFixes.fileBytes(of: echo) else {
                return
            }
            sendAsFile(.bytes(bytes, name: MediaSends.pastedTextName), echo.placement, echo.transaction, timeline)
        case .learnMore:
            if let url = SendingFixes.learnMoreURL(of: echo), let link = try? LinkURL(url.absoluteString) {
                navigate(.external(link))
            }
        case .contactAdministrator:
            if let url = SendingFixes.administratorURL(of: echo), let link = try? LinkURL(url.absoluteString) {
                navigate(.external(link))
            }
        case .reviewDevices:
            reviewDevices(echo.transaction, timeline)
        case .sendAnyway:
            sendAnyway(echo.transaction, timeline)
        case .reply, .react, .replyInThread, .edit, .copy, .copyLink, .delete, .viewSource, .loadMissing:
            break
        }
    }

    /// Copy Link: the event's permalink from the one permalink writer (`Permalink`, percent-encoded), routed through the
    /// room's `via` servers, once the store has said which they are.
    private func copyLink(to event: EventId, in room: RoomId) {
        let servers = permalinkServers
        linkReads.spawn { [weak self] in
            let via = await servers(room)
            guard let self else {
                return
            }
            self.pasteboard.clearContents()
            self.pasteboard.setString(Permalink.event(event, in: room, via: via), forType: .string)
        }
    }

    /// Copy: the message's text as plain text (pills by their text, links by their address), or the text of a message
    /// still being sent.
    private func copyText(of item: TimelineItem) {
        MessagePasteboard.copyText(of: item, to: pasteboard)
    }

    /// A row's interaction goes to the window, which toggles reactions, opens the picker, the thread card or the original.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        self.interaction(interaction, item, timeline, anchor)
    }

    /// A pill opens its destination in the timeline's account; a web link opens in the default browser.
    package func open(_ target: RegionTarget, in timeline: TimelineKey) {
        switch target {
        case .mention(let mention, let action):
            navigate(DestinationParser.resolve(MatrixLink(target: mention, action: action), in: timeline.account))
        case .link(let link):
            navigate(.external(link.url))
        case .spoiler, .disclosure:
            break
        }
    }

    /// Edits `message` in place in its row (DESIGN.md C61, Slack's `composer/047`), with focus in the editor; the
    /// composer keeps its draft and stays live. An edit already open ends first, with nothing saved.
    package func editInPlace(_ message: EditableMessage) {
        guard let composer else {
            return
        }
        endInlineEdit()
        let editor = InlineEditor(message: message, from: composer)
        guard timeline.showInlineEditor(editor.view, for: message.event) else {
            return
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
        }
        hostWindow?.makeFirstResponder(editor.composer.textView)
    }

    /// Takes the edit in place away, if one is open.
    private func endInlineEdit() {
        guard inlineEditor != nil else {
            return
        }
        inlineEditor = nil
        timeline.hideInlineEditor()
    }

    /// Moves keyboard focus into the composer.
    private func focusComposer() {
        guard let composer else {
            return
        }
        hostWindow?.makeFirstResponder(composer.textView)
    }
}

/// The composer's host: the parts of a key's effect that reach beyond the composer.
extension RoomPaneController: ComposerHost {
    /// Up in an empty composer: the newest own text message the timeline shows, loaded for editing.
    package func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        guard let model = timeline.model else {
            return .none
        }
        return NewestOwnMessage.lookup(
            in: timeline.displayed, capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current), thread: model.key.thread)
    }

    /// A slash command that is not a message goes to the window, for the room of the composer it was typed in.
    package func composer(_ composer: ComposerController, perform action: SlashAction) {
        slashCommand(action, composer.model.room)
    }

    /// Escape with nothing to cancel gives focus back to the timeline.
    package func composerReturnFocus(_ composer: ComposerController) {
        hostWindow?.makeFirstResponder(timeline.table)
    }

    /// Tab and Shift-Tab move along the window's key-view loop.
    package func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        switch direction {
        case .forward: hostWindow?.selectNextKeyView(nil)
        case .backward: hostWindow?.selectPreviousKeyView(nil)
        }
    }

    /// Pasted text the user chose to send as a file is sent as a text file, placed as the composer's text would be.
    package func composer(_ composer: ComposerController, sendAsFile text: String) {
        sendFiles([.bytes(Data(text.utf8), name: MediaSends.pastedTextName)], composer.model.placement)
    }

    /// A guest reached for an upload (a pasted or dropped file): the window explains that it needs a full account.
    package func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        needsFullAccount(action)
    }

    /// The composer was sent with attachment chips: each is sent as a media message placed as the composer's text would
    /// be (its thread, or the reply being written).
    package func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        sendFiles(
            attachments.map { attachment in
                switch attachment {
                case .file(let url): .file(url)
                case .image(let data, _): .bytes(data, name: MediaSends.pastedImageName)
                }
            }, placement)
    }

    /// The attachment chips changed: the composer grows or shrinks around them.
    package func composerAttachmentsChanged(_ composer: ComposerController) {
        view.needsLayout = true
    }

    /// Up in the empty composer, or ⌘E: the message is edited in place in its row.
    package func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {
        editInPlace(message)
    }
}

/// The composer's questions, as sheets on the window.
extension RoomPaneController: ComposerPrompting {
    /// "/name isn't a command. Send it as text?"
    package func composerAsksToSendUnknownCommand(_ name: String, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        ask("/\(name) isn't a command. Send it as text?", confirm: "Send as Text", answer: answer)
    }

    /// "This text is too long to paste. Send it as a file?"
    package func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        ask("This text is too long to paste. Send it as a file?", confirm: "Send as File", answer: answer)
    }

    /// The address of a link for the selection: cancelled until this window offers the link sheet.
    package func composerAsksForLink(answer: @escaping @MainActor (LinkAnswer) -> Void) {
        answer(.cancelled)
    }

    /// A yes-or-no sheet on the window, or a cancellation when the pane is not in a window.
    private func ask(_ question: String, confirm: String, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        guard let window = hostWindow else {
            answer(.cancelled)
            return
        }
        let alert = NSAlert()
        alert.messageText = question
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
            }
        }
    }
}

/// What the room pane shows.
package enum PaneContent {
    /// A room, with its composer.
    case room(ComposerController)
    /// A status line instead of a room.
    case status(String)
}
