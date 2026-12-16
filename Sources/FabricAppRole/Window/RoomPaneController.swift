package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRichText
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricTextLayout
package import FabricUI
internal import os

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
package final class RoomPaneController: ProgrammaticViewController {
    /// The height of a bar in the composer's place, before the composer's surface sizes it.
    package static let composerHeight: CGFloat = 44

    /// The window's timeline controller.
    package let timeline: TimelineViewController
    /// What the pane shows.
    package private(set) var content = PaneContent.status(nil)
    /// The banner shown above the timeline, if any.
    private var banner: NSView?
    /// The timeline whose trust statement the composer's trust row follows.
    private weak var trustFollowed: TimelineModel?
    /// The composer's surface at the card's foot: the shown room's composer, or the bar in its place ([C55], [C60]).
    package let composerSurface: ComposerSurfaceView
    /// The status line shown instead of a room.
    private let status = CenteredStatusLine(font: FabricFont.font(.emptyTitle), color: FabricColor.color(.metaText))
    /// Explains what the first Send does, beside the draft's editor.
    private let firstMessageNote = FormKit.label("", font: FabricFont.font(.emptyBody), ink: .metaText, lines: 0)
    /// Holds everything the pane draws (the banner, the transcript, the notice, the composer or its bar, the status
    /// line), filling the pane; the locked account's state hides it whole (`LockedAccountSlots`), so a room shown while
    /// the lock holds stays out of sight, and the pane never hides it itself. Files dropped anywhere on it go to the
    /// shown room's message box (`ConversationDropView`).
    package let body = ConversationDropView()
    /// The bar shown in the composer's place while the account cannot send in the shown room (an invite, a left room).
    package private(set) var standingBar: RoomStandingBar?
    /// Invitation actions are shown immediately below the conversation header.
    private var reviewingInvitation = false
    private var makeStandingBar: (() -> RoomStandingBar?)?
    /// What the shown room's bottom area shows.
    package private(set) var standing = PaneStanding.composer
    /// The content of the header's tab chosen in place of the message list (Threads, Pins or Files, DESIGN.md 3.7.3),
    /// or nil while the Messages tab shows the transcript and the composer.
    package private(set) var tabContent: NSViewController?
    /// The window's focus destination when a conversation tab replaces the focused transcript or composer.
    var focusTabContent: (NSViewController) -> Void = { _ in }
    /// Whether `tabContent` shows nothing yet (`TabContentWait`): its view stays hidden and the messages stay up until
    /// it shows something, so no frame shows an empty tab.
    private var tabWaits = false
    /// The tab shown before a chosen tab that shows nothing yet: it stays up in its place until the chosen tab shows
    /// something, so no frame shows the messages between two tabs.
    private var leavingTab: NSViewController?
    private var retainedTab: NSViewController?
    /// Whether a room status update leaves the substituted pane open.
    private var tabKeepsStatusUpdates = false

    /// Whether the recipient editor covers the room without replacing its transcript or composer.
    private var conversationCovered = false

    /// Whether the tab's content shows in place of the message list and the composer.
    private var tabShows: Bool {
        tabContent != nil && !tabWaits
    }
    /// Whether a tab's content covers the message list and the composer: the chosen tab's, or the leaving tab's while
    /// the chosen one shows nothing yet.
    private var tabCovers: Bool {
        tabShows || leavingTab != nil
    }
    /// Whether the chosen tab's content shows now: false while the messages still show, on the Messages tab or while a
    /// chosen tab's content shows nothing yet.
    package var showsTabContent: Bool {
        tabShows
    }
    /// The window the pane is in, set by the window controller (a view's own `window` is an unowned reference).
    package weak var hostWindow: NSWindow?
    /// The scope of the account the window shows, whose composers' questions go through it.
    package var accountUI: () -> AccountUIScope? = { nil }
    /// Opens destinations a link or pill names.
    package var navigate: (LinkResolution) -> Void = { _ in }
    /// Opens a web link of a message (a click, the link's Open Link, VoiceOver's press), asking first when its text shows
    /// another address than the one it goes to; the window sets it.
    var openLink: (LinkTarget) -> Void = { _ in }
    /// Hands a URL to the window's opener (the system's in the shipping app, a recorder in a test copy and in tests):
    /// Open in Maps' Apple Maps link.
    package var openExternal: (URL) -> Void = { _ in }
    /// Shows the profile of a person a row named (a user pill, a sender) in the conversation it was clicked in, so the
    /// profile names them as that conversation does; nil leaves it to `navigate`.
    package var showPerson: ((UserId, TimelineKey) -> Void)?
    /// Reacts to an event (the window asks which reaction, then sends it).
    package var react: (EventId, TimelineKey) -> Void = { _, _ in }
    /// A row's reactions, replies bar or reply context asked for something (DESIGN.md C49 to C54).
    package var interaction: (RowInteraction, TimelineItem, TimelineKey, NSView?) -> Void = { _, _, _, _ in }
    /// Opens the thread of a root in the thread card with focus in its composer (DESIGN.md C54).
    package var openThread: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Whether the window draws the rows of a thread's timeline: the window answers for the thread card, which shows
    /// them beside the conversation or beside the Threads tab; none by default.
    package var drawsThread: (TimelineKey) -> Bool = { _ in false }
    /// Deletes an own event (the window asks first, then redacts it).
    package var delete: (EventId, TimelineKey) -> Void = { _, _ in }
    /// End Poll… on a poll: the window asks "End this poll?" and ends it when confirmed.
    package var endPoll: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Forward… on a message (the window asks which conversation, then sends the copy there, DESIGN.md 3.8.5).
    package var forward: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Pin to Conversation or Unpin from Conversation on an event (the window applies it at once, DESIGN.md 3.8.5).
    package var editPins: (EventId, PinChoice, TimelineKey) -> Void = { _, _, _ in }
    /// Shows an event's source (the window reads it from the store and opens it in a window).
    package var showSource: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Report… on a row: the window's report form for the event.
    package var reportEvent: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Mark Unread from Here on a message of the conversation's timeline.
    package var markUnreadFrom: (EventId, TimelineKey) -> Void = { _, _ in }
    /// The item that turns notifications for a thread's replies off or on, read from the account's choice (the window
    /// reads it); none by default.
    package var repliesNotificationItem: (EventId, TimelineKey) async -> NSMenuItem? = { _, _ in nil }
    /// Try Again on an unsent message: the window sends it again with its transaction ID (DESIGN 3.12.3).
    package var retryOutgoing: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Asks for consent before sending a message that was held and then kept unencrypted.
    package var sendUnencrypted: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Delete Message on an unsent message: the window drops it and its echo (DESIGN 3.12.3).
    package var discardOutgoing: (TransactionId, TimelineKey) -> Void = { _, _ in }
    /// Try Again on a room act held for want of a connection: it is done once more, with a new hour.
    package var retryHeldAct: (IntentID, TimelineKey) -> Void = { _, _ in }
    /// Delete on a room act held for want of a connection: it leaves the queue and is never done.
    package var dropHeldAct: (IntentID, TimelineKey) -> Void = { _, _ in }
    /// Opens a media row in its viewer (the window fetches the original through the account's repository).
    package var openMedia: (MediaItem, TimelineKey) -> Void = { _, _ in }
    /// Marks a conversation read (the bar's Mark as Read, Escape in the transcript, R10): the window marks it as
    /// Conversation › Mark as Read does.
    package var markConversationRead: (TimelineKey) -> Void = { _ in }
    /// Saves a media row's original where the user chooses (Save to File…; the window asks for the place and fetches it).
    package var saveMedia: (MediaItem, TimelineKey) -> Void = { _, _ in }
    /// Sends files as media messages of the composer's room (chips or text sent as a file), placed in its
    /// thread or as a reply as the composer's placement says, each with the transaction its send takes; each file whose
    /// send ends without being recorded (it could not be staged, or its command could not be recorded) is handed to the
    /// unrecorded closure. The last closure releases the next message after local recording ends.
    package var sendFiles: (
        [PlannedFileSend], RoomId, MessagePlacement, AccountKey?, _ unrecorded: @escaping @MainActor (TransactionId) -> Void,
        _ finished: @escaping @MainActor () -> Void
    ) -> Void = { files, _, _, _, unrecorded, finished in
        files.forEach { unrecorded($0.transaction) }
        finished()
    }
    /// The timeline of the thread card whose composer is `composer`, if it is the thread card's: the thread model that
    /// composer came with, which the card's upload pill follows, so its files count as that card's uploads whether or not
    /// the card's timeline shows a model at the moment of the send.
    package var threadCardTimeline: (ComposerController) -> TimelineModel? = { _ in nil }
    /// Send as File on a message too long to send as text: the window sends the file where the message was going and
    /// drops the message only once the file's send is recorded, so a file that cannot be sent keeps the text (DESIGN
    /// 3.12.3).
    package var sendAsFile: (FileToSend, MessagePlacement, TransactionId, TimelineKey) -> Void = { _, _, _, _ in }
    package var chooseSmallerFile: (TimelineKey) -> Void = { _ in }
    /// Opens the account's published support contacts from an unsent message.
    package var contactServerSupport: (TimelineKey) -> Void = { _ in }
    /// Review Devices… on a message the trust policy holds back: the window shows the person whose changed identity
    /// holds it, so the user can verify them (DESIGN 3.12.2, C69).
    package var reviewDevices: (TransactionId, [HeldPerson], TimelineKey) -> Void = { _, _, _ in }
    /// Review Devices… on the composer's trust row: the window shows the first person whose identity changed, so the
    /// user can verify them (DESIGN 3.11.8, 3.14.6).
    package var reviewChangedIdentities: (TimelineKey) -> Void = { _ in }
    /// This Mac's per-conversation settings, where a closed line about devices their owners have not verified is kept.
    package var conversations: ConversationPreferences = .memory()
    /// Show People… on the composer's trust row: the window lists the people with devices they have not verified, whom
    /// the sentence does not name, in the Members tab (DESIGN 3.14.6).
    package var showUnverifiedPeople: ([UserId]) -> Void = { _ in }
    /// Send Anyway on a message the trust policy holds back: the window accepts the changed identities of exactly the
    /// people its row names, which sends it once no one else holds it (DESIGN 3.12.2, EI 1.18).
    package var sendAnyway: (TransactionId, [HeldPerson], TimelineKey) -> Void = { _, _, _ in }
    /// Carries out a composer's room command (`/invite`, `/topic`, `/join`, `/leave`, `/ban`, `/kick`, `/myroomnick`; ES 1.8.6
    /// rule 10) for the room that composer writes to: the composer has already emptied itself, so the window does it.
    package var slashCommand: (SlashAction, RoomId) -> Void = { _, _ in }
    /// Explains that an action needs a full account (ES 1.4.7's explanation sheet).
    package var needsFullAccount: (AccountAction) -> Void = { _ in }
    /// Opens Settings › Privacy & Security at This Mac (a message this Mac cannot decrypt, `UndecryptableText.fix`).
    package var openEncryptionSettings: () -> Void = {}
    /// Carries out an unreadable message's fix (Restore from Recovery Key…, Import Keys…, Set Up Recovery…, Verify This
    /// Mac…): the window opens its sheet over itself, as the same control does at the window's foot.
    package var openUnreadableFix: (TimelineRowAction) -> Void = { _ in }
    /// Where Copy and Copy Link write: the general pasteboard; tests give a pasteboard of their own.
    package var pasteboard = NSPasteboard.general
    /// The `via` servers of a link to a room of the shown account (spec appendices, "Routing"): the window reads them
    /// from the account's store through `RoomLinks.permalinkServers(of:)`.
    package var permalinkServers: @MainActor (RoomId) async -> [ServerName] = { _ in [] }
    /// The Copy Link reads still running.
    private let linkReads = ModelTasks()
    /// Keeps the composer's upload pill on the uploads sent from this card (DESIGN.md 3.11.8).
    private let uploads: ComposerUploadsFollower
    /// The message edited in place in the conversation, if any (DESIGN.md C61).
    package private(set) var inlineEditor: InlineEditor?
    /// Edits with typed changes kept while their room is not shown, so a room switch never throws them away.
    package let parkedEdits = ParkedInlineEdits()

    /// A pane over the window's timeline controller whose message box and edits follow `formatting`, the window's one
    /// formatting bar choice.
    package init(timeline: TimelineViewController, formatting: ComposerFormattingPreference = ComposerFormattingPreference()) {
        self.timeline = timeline
        composerSurface = ComposerSurfaceView(formatting: formatting)
        uploads = ComposerUploadsFollower(surface: composerSurface, timeline: timeline)
        super.init()
    }

    /// The composer of the shown room, if a room is shown.
    package var composer: ComposerController? {
        guard case .room(let composer) = content else {
            return nil
        }
        return composer
    }

    /// Room header refreshes can name the room's editor while it is covered by the recipient picker.
    /// A first-message draft already has its own subject.
    func showRoomSubject(_ subject: ComposerSubject) {
        guard case .room = content else { return }
        composerSurface.show(subject: subject)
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
            self?.timeline.composerReplyPreview(to: event) ?? .waiting
        }
        timeline.mediaTileChanged = { [weak self] row in
            guard case .item(.event(let event)) = row else { return }
            self?.composerSurface.replyPreviewMayHaveChanged(event: event)
        }
        timeline.displayedChanged = { [weak self] in
            guard let self else {
                return
            }
            if self.uploads.model !== self.timeline.model {
                self.uploads.follow(self.timeline.model)
            }
            self.composerSurface.replyPreviewMayHaveChanged()
            self.inlineEditRowsChanged()
            if self.trustFollowed !== self.timeline.model {
                self.followTrust(of: self.timeline.model)
            }
        }
        composerSurface.reviewDevices = { [weak self] in
            guard let self, let key = self.timeline.model?.key else {
                return
            }
            self.reviewChangedIdentities(key)
        }
        composerSurface.closeTrustLine = { [weak self] covered in
            guard let self, let key = self.timeline.model?.key else {
                return
            }
            if covered.contains(ComposerTrustCopy.thisMacCover) {
                self.conversations.closeThisMacLine(account: key.account)
            } else {
                self.conversations.closeUnverifiedDevicesLine(of: key.room, account: key.account, covering: covered)
            }
            self.composerSurface.showTrust(self.shownTrust(self.timeline.model?.trust?.state ?? .quiet, in: key))
        }
        composerSurface.showPeople = { [weak self] people in
            self?.showUnverifiedPeople(people)
        }
        composerSurface.verifyThisMac = { [weak self] in
            self?.openUnreadableFix(.verifyThisMac)
        }
        composerSurface.heightChanged = { [weak self] in
            self?.viewIfLoaded?.needsLayout = true
        }
        body.addSubview(composerSurface)
        body.addSubview(firstMessageNote)
        firstMessageNote.isHidden = true
        composerSurface.overlayHost = body
        body.dropSurface = composerSurface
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
        let tabFrame = NSRect(x: 0, y: 0, width: bounds.width, height: max(top, 0))
        placeTab(tabContent, at: tabFrame)
        placeTab(leavingTab, at: tabFrame)
        // The retained Activity tab is attached for fast navigation. Its frame is updated when it is shown.
        if tabCovers {
            return
        }
        switch content {
        case .room:
            composerSurface.frame.size.width = bounds.width
            // An invitation sits above the transcript. It has no typing indicator or Return hint below it.
            composerSurface.bottomInset = reviewingInvitation ? 0 : ComposerLayout.bottomInset
            let accessory = composerSurface.accessoryHeight(cardHeight: top)
            let invitationInset = reviewingInvitation ? FabricMetric[.space12] : 0
            let listHeight = max(top - accessory - invitationInset - ComposerLayout.listGap, 0)
            let composerY = reviewingInvitation ? top - accessory - invitationInset : 0
            let composerFrame = NSRect(x: 0, y: composerY, width: bounds.width, height: accessory)
            let listFrame = NSRect(x: 0, y: reviewingInvitation ? 0 : accessory + ComposerLayout.listGap, width: bounds.width, height: listHeight)
            ComposerGrowth.place(
                composer: composerSurface, at: composerFrame, transcript: timeline.view, at: listFrame)
            status.frame = .zero
        case .newConversation:
            timeline.view.frame = .zero
            composerSurface.bottomInset = ComposerLayout.bottomInset
            composerSurface.frame.size.width = bounds.width
            let accessory = composerSurface.accessoryHeight(cardHeight: bounds.height)
            composerSurface.frame = NSRect(x: 0, y: 0, width: bounds.width, height: accessory)
            let inset = ComposerLayout.sideInset
            let width = max(bounds.width - 2 * inset, 1)
            let fitting = firstMessageNote.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
            let height = ceil(fitting?.height ?? firstMessageNote.intrinsicContentSize.height)
            firstMessageNote.frame = CGRect(x: inset, y: accessory + FabricMetric[.space8], width: width, height: height)
        case .status:
            timeline.view.frame = .zero
            composerSurface.frame = .zero
            status.center(in: bounds, region: .conversation)
        }
    }

    private func placeTab(_ controller: NSViewController?, at frame: NSRect) {
        guard let controller, controller.view.frame != frame else { return }
        controller.view.frame = frame
        controller.view.needsLayout = true
    }

    /// Shows a room: its composer below the window's timeline (the session has already shown the room's model there),
    /// and a bar created only if the room's standing needs one.
    package func showRoom(composer: ComposerController, makeStandingBar: @escaping () -> RoomStandingBar?) {
        composer.host = self
        composer.prompts = self
        composer.window = hostWindow
        composer.textView.scrollTranscriptPage = { [weak timeline] direction in
            timeline?.scrollPage(direction) ?? false
        }
        standingBar?.removeFromSuperview()
        standingBar = nil
        self.makeStandingBar = makeStandingBar
        standing = .composer
        reviewingInvitation = false
        composerSurface.showReplacement(nil)
        apply(.room(composer))
    }

    /// Shows the composer or the standing bar of the shown room. A bar ends an edit in place of the room, and forgets one
    /// kept for it: the account can no longer send there, so a save could only fail.
    package func showStanding(_ standing: PaneStanding, reviewingInvitation: Bool = false) {
        self.standing = standing
        self.reviewingInvitation = reviewingInvitation
        timeline.expectsArrivals = standing == .composer
        let showsBar: Bool
        switch standing {
        case .composer:
            showsBar = false
        case .bar(let content):
            if standingBar == nil {
                standingBar = makeStandingBar?()
            }
            standingBar?.show(content)
            showsBar = true
            endInlineEdit()
            if let composer, let key = timeline.model?.key, key.room == composer.model.room {
                parkedEdits.drop(at: key)
            }
        }
        standingBar?.isHidden = !showsBar
        composerSurface.showReplacement(showsBar ? standingBar : nil)
        if isViewLoaded {
            view.needsLayout = true
        }
    }

    /// Shows New Message's conversation before it exists (a draft): no history, `line` above the composer saying what
    /// sending will do, `composer` at the foot, its attachments and first send going to `host` and its questions shown
    /// as sheets on the window.
    package func showNewConversation(composer: ComposerController, host: any ComposerHost, line: String) {
        showTabContent(nil)
        timeline.hide()
        composer.host = host
        composer.prompts = self
        composer.window = hostWindow
        composer.pendingFirstSend = { [weak self, weak composer] text, files in
            guard let self, let composer, self.newConversationComposer === composer else { return }
            self.showFirstSend(text, files: files, restoring: line)
        }
        apply(.newConversation(composer, line: line))
    }

    /// Keep a compact preview above the field from confirmation until the new room can draw its own echo.
    /// Bound it independently of message size and never read a file to show its name.
    private func showFirstSend(_ text: String?, files: [ComposerAttachment], restoring line: String) {
        guard isViewLoaded else { return }
        if let text {
            let sample = text.prefix(161)
            let words = sample.prefix(160).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let message = words + (sample.count > 160 ? "…" : "")
            let names = files.prefix(2).map { ComposerChipContent(attachment: $0, size: { _ in nil }).name }
            let preview = ([message] + names).filter { !$0.isEmpty }.joined(separator: "  ·  ")
            firstMessageNote.maximumNumberOfLines = 2
            firstMessageNote.stringValue = L10n.timelineSending() + "  " + preview
        } else {
            firstMessageNote.maximumNumberOfLines = 0
            firstMessageNote.stringValue = line
        }
        view.needsLayout = true
    }

    /// The note by the composer for a conversation that has yet to send its first message.
    package var draftLine: String? {
        guard case .newConversation(_, let line) = content else {
            return nil
        }
        return isViewLoaded ? firstMessageNote.stringValue : line
    }

    /// The composer of New Message's conversation before it exists, while it shows.
    package var newConversationComposer: ComposerController? {
        guard case .newConversation(let composer, _) = content else {
            return nil
        }
        return composer
    }

    /// Hides or reveals the existing pane without resetting its timeline, draft or selected tab.
    func setConversationCover(_ covered: Bool) {
        guard conversationCovered != covered else { return }
        // Hiding the first responder makes AppKit advance through the key loop. That can open
        // toolbar search (and build all its suggestions) just before the page takes focus.
        if covered, let window = hostWindow, let focused = window.firstResponder as? NSView, focused.isDescendant(of: view) {
            window.makeFirstResponder(nil)
        }
        conversationCovered = covered
        view.isHidden = covered
        updateTimelineAttention()
    }

    /// The transcript reports visible rows only when neither an alternate tab nor the recipient editor covers it.
    private func updateTimelineAttention() {
        timeline.setAttention(conversationCovered || tabContent != nil ? .setAside : .reported)
    }

    /// Clears the room and displays the optional fallback.
    package func showStatus(_ text: String?) {
        if !tabKeepsStatusUpdates { showTabContent(nil) }
        timeline.hide()
        apply(.status(text))
    }

    /// Shows `controller` in place of the message list and the composer (a header tab other than Messages, DESIGN.md
    /// 3.7.3), or, with nil, the message list and the composer again. The transcript keeps its model, rows and scroll
    /// position and the composer its draft; while covered, the transcript reports no visible row, so nothing under the
    /// tab is marked read.
    package func showTabContent(_ controller: NSViewController?, keepingWhenStatusChanges: Bool = false, returnsFocusToComposer: Bool = true) {
        tabKeepsStatusUpdates = controller != nil && keepingWhenStatusChanges
        guard controller !== tabContent else {
            return
        }
        // Messages again after a tab that had the keyboard: the message box takes it, as it has it on opening a
        // conversation (DECISIONS rule 5).
        let visible = leavingTab ?? (tabShows ? tabContent : nil)
        let keyboardInTab = visible.map { shown in
            (hostWindow?.firstResponder as? NSView)?.isDescendant(of: shown.view) == true || hostWindow?.firstResponder === hostWindow
        } ?? false
        if keyboardInTab, controller == nil, returnsFocusToComposer, case .room = content {
            // Hiding a focused tab makes AppKit choose its next key view, often the
            // toolbar search field. Resign here and focus the composer once visible.
            hostWindow?.makeFirstResponder(nil)
        }
        let previous = tabContent
        (previous as? any TabContentWait)?.mayShowSomething = nil
        tabContent = controller
        tabWaits = false
        if let controller {
            if controller.parent !== self {
                addChild(controller)
                body.addSubview(controller.view)
            }
            controller.view.isHidden = false
            if let waiting = controller as? any TabContentWait, waiting.showsNothingYet {
                tabWaits = true
                controller.view.isHidden = true
                waiting.mayShowSomething = { [weak self, weak waiting] in
                    guard let self, let waiting, waiting === self.tabContent, self.tabWaits, !waiting.showsNothingYet else {
                        return
                    }
                    waiting.mayShowSomething = nil
                    self.tabWaits = false
                    self.dropLeavingTab()
                    self.tabContent?.view.isHidden = false
                    self.showTabOrMessages()
                }
            }
        }
        if let previous, previous !== visible {
            remove(previous)
        }
        if tabWaits {
            leavingTab = visible
        } else {
            leavingTab = nil
            if let visible { remove(visible) }
        }
        updateTimelineAttention()
        showTabOrMessages()
        if returnsFocusToComposer, controller == nil, keyboardInTab, case .room = content {
            focusComposer()
        }
    }

    /// Keeps the account's Activity feed attached while Home or DMs is shown.
    func keepTabAttached(_ controller: NSViewController?) {
        guard retainedTab !== controller else { return }
        let previous = retainedTab
        retainedTab = controller
        if let previous, previous !== tabContent { remove(previous) }
        if let controller, controller.parent == nil {
            addChild(controller)
            controller.view.isHidden = true
            body.addSubview(controller.view)
            view.needsLayout = true
        }
    }

    /// Takes the leaving tab off the pane.
    private func dropLeavingTab() {
        guard let leaving = leavingTab else {
            return
        }
        leavingTab = nil
        remove(leaving)
    }

    /// Takes a tab's content off the pane.
    private func remove(_ tab: NSViewController) {
        if tab === retainedTab {
            tab.view.isHidden = true
            return
        }
        tab.view.isHidden = false
        tab.view.removeFromSuperview()
        tab.removeFromParent()
    }

    /// Shows the tab's content, or the message list and the composer, as `tabCovers` says.
    private func showTabOrMessages() {
        guard isViewLoaded else {
            return
        }
        switch content {
        case .room:
            if tabShows, let tabContent, let responder = hostWindow?.firstResponder as? NSView,
                responder.isDescendant(of: timeline.view) || responder.isDescendant(of: composerSurface)
            {
                focusTabContent(tabContent)
            }
            timeline.view.isHidden = tabCovers
            composerSurface.isHidden = tabCovers
        case .newConversation:
            composerSurface.isHidden = tabCovers
            firstMessageNote.isHidden = tabCovers
        case .status(let text):
            status.show(tabCovers ? nil : text)
        }
        view.needsLayout = true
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

    /// Puts `content` on screen. An edit in place of the room shown before leaves with it: kept for when the room shows
    /// again when it holds typed changes, ended otherwise; an edit kept for the room shown now comes back once its row
    /// shows.
    private func apply(_ content: PaneContent) {
        leaveInlineEdit()
        self.content = content
        guard isViewLoaded else {
            return
        }
        firstMessageNote.isHidden = true
        switch content {
        case .room(let composer):
            composerSurface.bind(composer)
            composerSurface.showReplacement(standingBar.flatMap { $0.isHidden ? nil : $0 })
            timeline.view.isHidden = tabCovers
            composerSurface.isHidden = tabCovers
            status.show(nil)
        case .newConversation(let composer, let line):
            standingBar?.removeFromSuperview()
            standingBar = nil
            makeStandingBar = nil
            standing = .composer
            composerSurface.showReplacement(nil)
            composerSurface.bind(composer)
            timeline.view.isHidden = true
            composerSurface.isHidden = false
            status.show(nil)
            firstMessageNote.maximumNumberOfLines = 0
            firstMessageNote.stringValue = line
            firstMessageNote.isHidden = false
        case .status(let text):
            standingBar?.removeFromSuperview()
            standingBar = nil
            makeStandingBar = nil
            standing = .composer
            composerSurface.showReplacement(nil)
            composerSurface.bind(nil)
            timeline.view.isHidden = true
            composerSurface.isHidden = true
            status.show(tabCovers ? nil : text)
        }
        view.needsLayout = true
        restoreParkedEdit()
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

    /// The thread `root`'s notification item for a row's menu, while the window draws the rows of `timeline`.
    package func repliesNotificationItem(root: EventId, in timeline: TimelineKey) async -> NSMenuItem? {
        guard drawsRows(of: timeline) else {
            return nil
        }
        return await repliesNotificationItem(root, timeline)
    }

    /// Marks the conversation of `timeline` read, while the window draws its rows (a locked account's page marks nothing).
    package func markRead(_ timeline: TimelineKey) {
        guard drawsRows(of: timeline) else {
            return
        }
        markConversationRead(timeline)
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
    /// Copy puts the message's text on the pasteboard and Copy Link the event's matrix.to link; React, Forward…, Pin,
    /// Unpin, Delete and View Source go to the window, which asks or reads the store first; Load Missing goes back to the
    /// timeline, which loads a gap's history itself.
    ///
    /// The action belongs to the row it is on, wherever its timeline shows: a thread card's row acts while the card is
    /// drawn, also beside the Threads tab, which hides the conversation's transcript. A row the window does not draw
    /// takes no action (`drawsRows(of:)`): under a locked account's page (DESIGN.md 3.20.6) the timeline keeps its rows
    /// and its selection, and a reply begun or a reaction chosen there would be queued from the locked page and sent once
    /// the lock lifts. What goes to this pane's own composer or transcript (Reply, a reply within a thread, Edit) needs
    /// them drawn as well, so no reply or editor is begun where nobody sees it.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        guard drawsRows(of: timeline) else {
            return
        }
        switch action {
        case .loadMissing, .showMessage:
            self.timeline.perform(action, on: item)
            return
        case .explainUnreadable:
            // The row opens Why? over its own link (`TimelineRowView.perform`); nothing reaches the window.
            return
        case .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac:
            openUnreadableFix(action)
            return
        case .openEncryptionSettings:
            openEncryptionSettings()
            return
        case .copy:
            copyText(of: item)
            return
        case .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway, .deleteUnsent, .dismissNotice:
            fix(action, on: item, in: timeline)
            return
        case .saveToFile:
            if case .media(let media) = item.content {
                saveMedia(media, timeline)
            }
            return
        case .open:
            openRow(item, in: timeline)
            return
        case .openInMaps:
            // The position goes to the Maps app only now, chosen; drawing the card fetched nothing.
            if case .location(let location) = item.content, let card = LocationCard(location) {
                Log.ui.notice("Open in Maps chosen")
                openExternal(card.mapsURL)
            }
            return
        case .cancelUpload:
            if case .outgoing(let echo) = item.content {
                Log.ui.notice("Cancel Upload chosen")
                discardOutgoing(echo.transaction, timeline)
            }
            return
        case .viewReactions:
            // The timeline shows the list itself (`TimelineViewController.showReactions`); nothing reaches the app.
            return
        case .reply, .replyInThread, .edit, .copyLink, .forward, .pin, .unpin, .react, .delete, .viewSource, .report, .endPoll, .pollDetails,
            .markUnreadFromHere:
            break
        }
        guard let event = item.shownEvent else {
            return
        }
        switch action {
        case .reply:
            guard drawsOwnTranscript else {
                return
            }
            composer?.beginReply(to: event, thread: timeline.thread)
            focusComposer()
        case .replyInThread:
            switch TimelineRowAction.threadReply(on: item, in: timeline.thread) {
            case .withheld: return
            case .newThread(let root): openThread(root, timeline)
            case .withinThread(let root, let target):
                guard drawsOwnTranscript else {
                    return
                }
                composer?.beginReply(to: target, thread: .thread(root: root))
                focusComposer()
            }
        case .edit:
            guard drawsOwnTranscript else {
                return
            }
            guard case .message(let message) = item.content, message.header.authorship == .own else {
                Log.ui.notice("Edit opened nothing: the row is not an own message")
                return
            }
            editInPlace(EditableMessage(message))
        case .copyLink:
            copyLink(to: event, in: timeline.room)
        case .react:
            react(event, timeline)
        case .forward:
            forward(event, timeline)
        case .pin:
            editPins(event, .pin, timeline)
        case .unpin:
            editPins(event, .unpin, timeline)
        case .delete:
            delete(event, timeline)
        case .endPoll:
            endPoll(event, timeline)
        case .viewSource:
            showSource(event, timeline)
        case .report:
            reportEvent(event, timeline)
        case .markUnreadFromHere:
            // The conversation's own line: of a thread's rows only its root offers it (`TimelineRowAction.available`).
            guard timeline.thread == .main || timeline.thread == .thread(root: event) else {
                return
            }
            markUnreadFrom(event, TimelineKey(account: timeline.account, room: timeline.room, thread: .main))
        case .copy, .loadMissing, .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway, .deleteUnsent, .showMessage, .openEncryptionSettings,
            .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
            .saveToFile, .cancelUpload, .dismissNotice, .open, .openInMaps, .viewReactions, .pollDetails:
            break
        }
    }

    /// Whether the window draws the rows of `timeline`: none while a locked account's page covers the pane; the
    /// conversation's while its transcript shows (not under the Threads tab); a thread's while the card that shows it is
    /// drawn (`drawsThread`).
    private func drawsRows(of timeline: TimelineKey) -> Bool {
        switch timeline.thread {
        case .main: return !body.isHiddenOrHasHiddenAncestor && drawsOwnTranscript
        case .thread: return drawsThread(timeline)
        }
    }

    /// Follows `model`'s trust statement into the composer's trust row (DESIGN 3.11.8, 3.14.6): shows it now and at each
    /// change for as long as `model` is the timeline shown; a timeline with no statement (a thread's) leaves the row quiet.
    private func followTrust(of model: TimelineModel?) {
        trustFollowed?.trust?.changed = nil
        trustFollowed = model
        model?.trust?.changed = { [weak self, weak model] state in
            guard let self, let model, self.trustFollowed === model else {
                return
            }
            self.composerSurface.showTrust(self.shownTrust(state, in: model.key))
        }
        let state = model?.trust?.state ?? .quiet
        composerSurface.showTrust(model.map { shownTrust(state, in: $0.key) } ?? state)
    }

    /// What the composer says of `state` in the conversation of `key`: the line about devices their owners have not
    /// verified stays closed while every such device is one it covered when the person closed it (DESIGN 3.11.8); a
    /// changed identity and devices Fabric could not get are said as they are.
    private func shownTrust(_ shown: ConversationTrust, in key: TimelineKey) -> ConversationTrust {
        var state = shown
        if state.thisMacUnverified, conversations.thisMacLineClosed(account: key.account) {
            state = ConversationTrust(
                changed: state.changed, unsigned: state.unsigned, unreadDevices: state.unreadDevices, unverifiedPeople: state.unverifiedPeople,
                wronglyListed: state.wronglyListed)
        }
        guard state.changed.isEmpty, !state.thisMacUnverified, state.unreadDevices.isEmpty, !state.unsigned.isEmpty else {
            return state
        }
        let closed = conversations.closedUnverifiedDevices(of: key.room, account: key.account)
        let current = Set(state.unsigned.flatMap { owner in owner.deviceIDs.map { "\(owner.user.rawValue)|\($0.rawValue)" } })
        guard !closed.isEmpty, current.isSubset(of: closed) else {
            return state
        }
        return .quiet
    }

    /// Whether the conversation's transcript, and the composer under it, are drawn.
    private var drawsOwnTranscript: Bool {
        !self.timeline.view.isHiddenOrHasHiddenAncestor
    }

    /// A fix of an unsent message (DESIGN 3.12.2, 3.12.3), acting on its transaction: Try Again sends it again, Delete
    /// Message drops it, Send Now sends a message held for want of a connection, Send as File sends its text as a text file in its timeline and drops the message, Learn More
    /// and Contact Administrator open the page or address the server's refusal named, and on a message the trust policy
    /// holds back Review Devices… shows the person holding it and Send Anyway accepts their changed identity.
    private func fix(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        // A message whose reaction, edit or deletion was held for want of a connection: Send Now and Delete act on that
        // held item, never on the message.
        if SendingFixes.heldWords(of: item) != nil, let held = SendingFixes.transaction(of: item) {
            switch action {
            case .sendNow: retryOutgoing(held, timeline)
            case .deleteUnsent: discardOutgoing(held, timeline)
            default: break
            }
            return
        }
        guard case .outgoing(let echo) = item.content else {
            return
        }
        // A room act held for want of a connection (an invitation, a setting, a join): Try Again and Delete act on it.
        if let act = echo.heldAct {
            switch action {
            case .tryAgain: retryHeldAct(act.intent, timeline)
            case .deleteUnsent: dropHeldAct(act.intent, timeline)
            default: break
            }
            return
        }
        switch action {
        case .tryAgain, .sendNow:
            // Send Now on a message held after an hour without a connection reopens it as Try Again does, with a new hour.
            retryOutgoing(echo.transaction, timeline)
        case .sendUnencrypted:
            sendUnencrypted(echo.transaction, timeline)
        case .deleteUnsent, .dismissNotice:
            // Dismissing a cancelled upload's notice is the same cancel of its row, which has no intent left: it goes.
            discardOutgoing(echo.transaction, timeline)
        case .sendAsFile:
            guard let bytes = SendingFixes.fileBytes(of: echo) else {
                return
            }
            sendAsFile(.bytes(bytes, name: MediaSends.pastedTextName), echo.placement, echo.transaction, timeline)
        case .chooseSmallerFile:
            if case .blocked(.fileTooLarge) = echo.phase { chooseSmallerFile(timeline) }
        case .learnMore:
            if let url = SendingFixes.learnMoreURL(of: echo), let link = try? LinkURL(url.absoluteString) {
                navigate(.external(link))
            }
        case .contactAdministrator:
            if let url = SendingFixes.administratorURL(of: echo), let link = try? LinkURL(url.absoluteString) {
                navigate(.external(link))
            }
        case .contactServerSupport:
            if SendingFixes.canUseServerSupport(echo) {
                contactServerSupport(timeline)
            }
        case .reviewDevices:
            reviewDevices(echo.transaction, echo.heldPeople, timeline)
        case .sendAnyway:
            sendAnyway(echo.transaction, echo.heldPeople, timeline)
        case .reply, .react, .replyInThread, .edit, .copy, .copyLink, .forward, .pin, .unpin, .delete, .viewSource, .report, .loadMissing, .showMessage,
            .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
            .saveToFile, .cancelUpload, .open, .openInMaps, .endPoll,
            .viewReactions, .pollDetails, .markUnreadFromHere:
            break
        }
    }

    /// Copy Link: the event's permalink from the one permalink writer (`Permalink`, percent-encoded), routed through the
    /// room's `via` servers, once the store has said which they are.
    func copyLink(to event: EventId, in room: RoomId) {
        let servers = permalinkServers
        linkReads.spawn { [weak self] in
            let via = await servers(room)
            guard let self else {
                return
            }
            // An event or room whose ID is outside the identifier grammar has no link: the row offers no Copy Link
            // for it, and a stray action copies nothing rather than a link made of the server's bytes.
            guard let link = Permalink.event(event, in: room, via: via) else {
                return
            }
            self.pasteboard.clearContents()
            self.pasteboard.setString(link, forType: .string)
        }
    }

    /// Copy: the message's text as plain text (pills by their text, links by their address), or the text of a message
    /// still being sent.
    func copyText(of item: TimelineItem) {
        MessagePasteboard.copyText(of: item, to: pasteboard)
    }

    /// A row's interaction goes to the window, which toggles reactions, opens the picker, the thread card or the original.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        self.interaction(interaction, item, timeline, anchor)
    }

    /// A pill opens its destination in the timeline's account, a person's profile in the timeline's conversation; a web
    /// link opens in the default browser.
    package func open(_ target: RegionTarget, in timeline: TimelineKey) {
        switch target {
        case .mention(.user(let user), nil) where showPerson != nil:
            showPerson?(user, timeline)
        case .mention(let mention, let action):
            navigate(DestinationParser.resolve(MatrixLink(target: mention, action: action), in: timeline.account))
        case .link(let link):
            openLink(link)
        case .spoiler, .disclosure:
            break
        }
    }

    /// Edits `message` in place in its row (DESIGN.md C61, Slack's `message-actions/033`), with focus in the editor; the
    /// composer keeps its draft and stays live. An edit already open ends first, with nothing saved.
    package func editInPlace(_ message: EditableMessage) {
        guard let composer else {
            Log.ui.notice("Edit opened nothing: the pane has no composer")
            return
        }
        guard let key = timeline.model?.key else {
            Log.ui.notice("Edit opened nothing: the timeline shows no conversation")
            return
        }
        guard key.room == composer.model.room else {
            Log.ui.notice("Edit opened nothing: the composer belongs to another conversation than the timeline")
            return
        }
        if let current = inlineEditor, current.timeline == key, current.message.event == message.event {
            hostWindow?.makeFirstResponder(current.composer.textView)
            return
        }
        endInlineEdit()
        let editor = InlineEditor(message: message, from: composer, formatting: composerSurface.formatting, in: key)
        guard install(editor) else {
            Log.ui.notice("Edit opened nothing: the timeline does not show the message's row")
            editor.close()
            return
        }
        Log.ui.notice("Edit opened the message's editor in its row")
        editor.view.focusNewEdit(in: hostWindow)
    }

    /// Shows `editor` in its message's row and follows it until it ends; whether the row is shown.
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
            self.endInlineEdit { [weak self] in
                self?.focusComposer()
            }
        }
        editor.onHeightChanged = { [weak self] in
            self?.timeline.inlineEditorHeightChanged()
        }
        editor.onDeleteRequested = { [weak self] event in
            guard let self, let key = self.timeline.model?.key else {
                return
            }
            self.delete(event, key)
        }
        return true
    }

    /// Takes the edit in place away, if one is open, with its suggestions panel; a saved edit's editor stays over its row
    /// until the row shows the save; `then` runs once the editor is gone.
    private func endInlineEdit(then: @escaping @MainActor () -> Void = {}) {
        guard let editor = inlineEditor else {
            return
        }
        inlineEditor = nil
        editor.close()
        if editor.saved {
            timeline.hideInlineEditorOnceSaved(then: then)
        } else {
            timeline.hideInlineEditor()
            then()
        }
    }

    /// The edit leaves with its room: kept when it holds typed changes, ended otherwise.
    private func leaveInlineEdit() {
        guard let editor = inlineEditor, editor.hasChanges else {
            endInlineEdit()
            return
        }
        inlineEditor = nil
        timeline.hideInlineEditor()
        parkedEdits.park(editor)
    }

    /// The rows changed: an edit of a message that went away ends, and an edit kept for the shown room comes back once
    /// its row shows.
    private func inlineEditRowsChanged() {
        if inlineEditor != nil, timeline.inlineEditedMessageIsGone {
            endInlineEdit()
        }
        restoreParkedEdit()
    }

    /// Shows the edit kept for the shown room again, beside its composer, once its row shows and while the room's
    /// composer is shown.
    private func restoreParkedEdit() {
        guard inlineEditor == nil, isViewLoaded, case .composer = standing, let composer, let key = timeline.model?.key, key.room == composer.model.room,
            let editor = parkedEdits.take(at: key, for: composer, in: timeline.displayed)
        else {
            return
        }
        if !install(editor) {
            editor.close()
        }
    }

    /// Moves keyboard focus into the composer.
    private func focusComposer() {
        guard let composer, !composer.textView.isHiddenOrHasHiddenAncestor else {
            return
        }
        hostWindow?.makeFirstResponder(composer.textView)
    }
}

/// The composer's host: the parts of a key's effect that reach beyond the composer.
extension RoomPaneController: ComposerHost {
    /// Typing in the visible composer takes ownership of the conversation's reading position.
    package func composerDidEditText(_ composer: ComposerController) {
        guard self.composer === composer else {
            return
        }
        timeline.model?.keepOpeningPosition()
    }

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
        guard let room = composer.model.room else {
            return
        }
        slashCommand(action, room)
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
        send([.bytes(Data(text.utf8), name: MediaSends.pastedTextName)], from: composer, placement: composer.model.placement)
    }

    /// Sends `files` from `composer`, placed as `placement` says, each with a transaction of its own. The sends are noted
    /// first on the timeline of the card the composer belongs to (the conversation's or the thread card's), so each
    /// card's upload pill shows the uploads sent from that card and no other's (DESIGN.md 3.11.8: "sent from this card"):
    /// the conversation's shows those it sends into a thread (Reply in Thread), the thread card's never shows them. A
    /// send that is never recorded has its note dropped again.
    private func send(_ files: [FileToSend], from composer: ComposerController, placement: MessagePlacement) {
        guard let room = composer.model.room else { return }
        let planned = files.map { PlannedFileSend(file: $0, transaction: .generate()) }
        let card = composer === self.composer ? timeline.model : threadCardTimeline(composer)
        card?.noteCardUploads(planned.map(\.transaction))
        sendFiles(planned, room, placement, composer.draftKey?.account, { [weak card] transaction in
            card?.forgetCardUploads([transaction])
        }, composer.recordingFiles())
    }

    /// A guest reached for an upload (a pasted or dropped file): the window explains that it needs a full account.
    package func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        needsFullAccount(action)
    }

    /// The composer was sent with attachment chips: each is sent as a media message placed as the composer's text would
    /// be (its thread, or the reply being written).
    package func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        send(Self.filesToSend(attachments), from: composer, placement: placement)
    }

    /// Maps attachment chips to uploads in display order, naming pasted images consistently.
    static func filesToSend(_ attachments: [ComposerAttachment]) -> [FileToSend] {
        attachments.map { attachment in
            switch attachment {
            case .file(let url): .file(url)
            case .image(let data, _): .bytes(data, name: MediaSends.pastedImageName)
            }
        }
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
        ask(L10n.composerUnknownCommandTitle(command: name), confirm: L10n.composerSendAsText(), shortcuts: .sendAsText, answer: answer)
    }

    /// "This text is too long to paste. Send it as a file?"
    package func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        ask(L10n.composerSendAsFileTitle(), confirm: L10n.composerSendAsFile(), shortcuts: .sendAsFile, answer: answer)
    }

    /// Slack's Add link sheet on the window for the account whose composer asks: the link's words, starting as `text`,
    /// and its address; cancelled when the pane is not in a window or shows no account.
    package func composerAsksForLink(text: String, answer: @escaping @MainActor (LinkAnswer) -> Void) {
        guard let window = hostWindow, let ui = accountUI() else {
            answer(.cancelled)
            return
        }
        ui.askForLink(text: text, on: window, answer: answer)
    }

    /// A yes-or-no sheet on the window for the account whose composer asks (`accountUI`), or a cancellation when the
    /// pane is not in a window or shows no account; the sheet goes, unanswered, when that account leaves.
    private func ask(
        _ question: String, confirm: String, shortcuts: Confirmation.ShortcutContext, answer: @escaping @MainActor (PromptAnswer) -> Void
    ) {
        guard let window = hostWindow, let ui = accountUI() else {
            answer(.cancelled)
            return
        }
        ui.confirm(Confirmation(message: question, detail: "", confirmTitle: confirm, shortcuts: shortcuts), on: window, answer: answer)
    }
}

/// What the room pane shows.
package enum PaneContent {
    /// A room, with its composer.
    case room(ComposerController)
    /// A fallback line or an empty body while a full page owns the presentation.
    case status(String?)
    /// New Message's conversation before it exists (DESIGN.md 3.17.1): an empty body with this composer at its foot.
    case newConversation(ComposerController, line: String)
}

/// Which way a row's pin action changes the room's pinned list.
nonisolated package enum PinChoice: Sendable, Equatable {
    /// Pin to Conversation.
    case pin
    /// Unpin from Conversation.
    case unpin
}
