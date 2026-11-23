package import AppKit
internal import AVKit
package import FabricComponents
internal import FabricMedia
package import FabricCore
package import FabricPresentation
package import FabricSync
internal import FabricStrings

/// The composer at the foot of a card (DESIGN.md 3.11, [C55], [C56]): Slack's message box, a rounded rectangle (radius 8)
/// with a 1 pt edge, in line with the messages' avatars and 20 pt above the card's bottom, with the strip under it (the
/// typing line and the new-line hint while there is text).
///
/// One `NSGlassEffectContainerView` holds one regular `NSGlassEffectView`: Liquid Glass is the one way the box differs
/// from Slack's. Everything inside the glass is plain, top to bottom: the context bands (notice, upload, reply), Slack's
/// formatting bar, the text, the chip band, and the tool row with + first, then Aa, Emoji and Mention, a rule, Commands,
/// and Send at the far right. Send is drawn inside the glass, so it reads as part of the composer's one surface. A bar
/// that replaces the composer ([C60]) takes the same glass. In a right-to-left language every part inside the box and
/// in the strip is measured from the right edge (DESIGN.md 3.0): + at the right, Send at the far left.
///
/// The view is the card's bottom accessory: the host sizes it with `accessoryHeight(cardHeight:)`, places it at the
/// card's bottom across the card's width, and ends the list 10 pt above the glass.
///
/// ```swift
/// let surface = ComposerSurfaceView()
/// surface.bind(composer)
/// surface.show(subject: ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false))
/// surface.frame.size.height = surface.accessoryHeight(cardHeight: card.bounds.height)
/// ```
package final class ComposerSurfaceView: ComposerFlippedView {
    /// The composer shown, if any.
    package private(set) weak var composer: ComposerController?
    /// The conversation the placeholder names.
    package private(set) var subject = ComposerSubject(name: "", glyph: nil, notEncrypted: false)
    /// The app's formatting bar choice this surface follows.
    package let formatting: ComposerFormattingPreference
    /// Whether the formatting bar shows (Aa on).
    package var formattingShown: Bool {
        formatting.shown
    }
    /// The placeholder as drawn, cut to its width.
    package private(set) var placeholder = ComposerPlaceholder(lead: "", glyph: nil, name: nil, suffix: nil)
    /// Whether the window is key, which Send's tint and the caret follow. Binding reads the window's state: a window on
    /// screen that is not key (an app launched in the background) leaves Send untinted until it becomes key; a window
    /// never ordered on screen (an offscreen render) draws as a key window.
    package var keyState = WindowKeyState.key {
        didSet {
            guard keyState != oldValue else {
                return
            }
            refresh()
        }
    }
    /// The message replied to, as the host finds it in the card's transcript; the host calls
    /// `replyPreviewMayHaveChanged()` whenever the transcript changes. Once the row named its original, a later
    /// `.waiting` for the same message (the original left the transcript's window) keeps what the row shows.
    package var replyPreview: (EventId) -> ComposerReplyPreview = { _ in .waiting }
    /// A visual chip's thumbnail (a photo's or pasted image's, within 180 pixels, or a video's first frame), read off the
    /// main actor while the chip shows the photo or video glyph.
    package var thumbnail: @Sendable (ComposerAttachment) async -> CGImage? = ComposerSurfaceView.readThumbnail
    /// A video chip's length in seconds, read off the main actor with its frame; `nil` when it can't be read.
    package var videoLength: @Sendable (URL) async -> Double? = ComposerSurfaceView.readLength
    /// The byte count of a file chip, as the host reads it; read once when the chip is made, never on a keystroke.
    package var fileSize: @MainActor (URL) -> Int64? = ComposerSurfaceView.defaultSize
    /// Reads a window's key state: `nil` for a window not on screen, which has none to read; tests answer it.
    package var readKeyState: @MainActor (NSWindow) -> WindowKeyState? = ComposerSurfaceView.keyState(of:)
    /// The work the surface did, which ES-B5 counts per keystroke.
    package private(set) var statistics = ComposerSurfaceStatistics()
    /// Opens the panel that chooses files for Photos… and Files… as a sheet on the window it is given; tests answer it.
    package var choose: @MainActor (_ visual: Bool, _ window: NSWindow?, _ chosen: @escaping @MainActor ([URL]) -> Void) -> Void = ComposerSurfaceView.openPanel
    /// The surface's height changed: the host lays the card out again.
    package var heightChanged: @MainActor () -> Void = {}
    /// Sends the account's location from the composer (the Add menu's Location, DESIGN.md C57); nil leaves Location out.
    package var shareLocation: (@MainActor (ComposerController) -> Void)?
    /// Opens the sticker picker for the composer from the view it springs from (the + circle); nil hides Stickers.
    package var chooseSticker: (@MainActor (ComposerController, NSView) -> Void)?
    /// Starts the poll the composer's poll editor wrote; the host answers the composer with `pollStarted()` or
    /// `pollNotStarted()`. Without it the Add menu offers no Poll.
    package var sendPoll: (@MainActor (ComposerController, PollStartDraft) -> Void)?

    /// The glass's container.
    package let glassContainer = NSGlassEffectContainerView()
    /// The composer's one glass shape.
    package let glass = NSGlassEffectView()
    /// The glass's content.
    private let content = ComposerBoxContentView()
    /// The plain body under everything inside the glass: none in light, Slack's graphite in dark (`composerBody`).
    package let body = ComposerFillView(fill: .composerBody, radius: ComposerLayout.radius)
    /// The text area.
    private let textScroll = NSScrollView()
    /// The placeholder.
    package let placeholderField = ComposerPlaceholderLabel(labelWithString: "")
    /// The + circle's disc.
    private let plusDisc = ComposerFillView(fill: .glassFill, radius: ComposerLayout.cell / 2)
    /// The + button.
    package let plusButton = ComposerSymbolButton(symbol: SymbolUse(.plus, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerAdd())
    /// Aa.
    package let formattingButton = ComposerSymbolButton(
        symbol: SymbolUse(.textformat, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerFormatting(), tooltip: L10n.composerHideFormatting())
    /// Emoji.
    package let emojiButton = ComposerSymbolButton(symbol: SymbolUse(.fabricFaceSmiling, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerEmoji())
    /// Mention.
    package let mentionButton = ComposerSymbolButton(symbol: SymbolUse(.at, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerMention())
    /// Commands.
    package let commandsButton = ComposerSymbolButton(
        symbol: SymbolUse(.fabricSlashSquare, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerCommands())
    /// The rule between Mention and Commands, where Slack rules off its next group.
    package let toolRule = ComposerFillView(fill: .composerEdge, radius: 0)
    /// The overflow cell a narrow box shows after Mention in place of the rule and Commands, Slack's "⋯".
    package let moreToolsButton = ComposerSymbolButton(
        symbol: SymbolUse(.ellipsis, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerMoreTools())
    /// The box's edge, over everything inside the glass.
    package let edge = ComposerEdgeView()
    /// The keyboard focus ring round the box, outside the glass.
    package let focusRing = ComposerFocusRingView()
    /// Whether the field took the focus from the keyboard (Tab or F6), which draws Slack's focus ring round the box; a
    /// click into the field only darkens the edge.
    package private(set) var keyboardFocused = false {
        didSet {
            guard keyboardFocused != oldValue else {
                return
            }
            needsLayout = true
        }
    }
    /// The event that moved the focus into the field; tests answer it.
    package var focusEvent: @MainActor () -> NSEvent? = { NSApp.currentEvent }
    /// The tools' symbol size: Slack's 16 pt glyphs.
    package static let toolSymbol: CGFloat = 16
    /// Send.
    package let sendButton = ComposerSendButton()
    /// The notice row.
    package let noticeRow = ComposerNoticeBand(
        kind: .validation, inset: ComposerLayout.textInset, image: FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13)),
        font: FabricFont.font(.composerFillQuote), look: { ComposerSurfaceView.noticeLook(glyph: .warningGlyph) })
    /// The trust row: what the conversation says about the trust of the people in it, while it says anything.
    package let trustRow: ComposerNoticeBand
    /// The native link whose action is selected from the current trust statement.
    package let trustReview: ContentLinkButton
    /// Dismisses the line about devices their owners have not verified.
    package let trustClose: ComposerSymbolButton
    /// Review Devices… on the trust row was chosen: the host shows the first person whose identity changed.
    package var reviewDevices: (() -> Void)?
    /// The trust row's close control on the line about devices their owners have not verified, with the devices
    /// ("user|device") that line covered: the host remembers them and shows the conversation's trust again.
    package var closeTrustLine: ((Set<String>) -> Void)?
    /// Show People… on the trust row: lists the people with devices they have not verified in the Members tab.
    package var showPeople: (([UserId]) -> Void)?
    /// Verify This Mac… on the trust row, while this Mac is not verified.
    package var verifyThisMac: (() -> Void)?
    /// Slack's upload pill above the box, over the list, in the host's `overlayHost`.
    package let uploadPill = ComposerUploadPill()
    /// The view the host lays the card out in, over whose list the upload pill floats: the host sets it once it has
    /// added the surface, so the pill lies above the list and the surface.
    package weak var overlayHost: NSView? {
        didSet {
            uploadPill.removeFromSuperview()
            overlayHost?.addSubview(uploadPill)
            needsLayout = true
        }
    }
    /// The conversation card that takes files dropped on it, whose drags the bound message box passes on.
    package weak var dropCard: ConversationDropView? {
        didSet {
            composer?.textView.dropCard = dropCard
        }
    }
    /// The reply row.
    package let replyRow = ComposerReplyRow()
    /// The poll editor's band (C44), while the composer is the poll editor.
    package let pollRow = ComposerPollEditorRow()
    /// The formatting row.
    package private(set) lazy var formattingRow = ComposerFormattingRow(target: self, action: #selector(formatCell(_:)))
    /// The chip band.
    private let chipScroll = NSScrollView()
    /// The chips' document view.
    private let chipDocument = ComposerFlippedView()
    /// The chips shown, in order.
    package private(set) var chips: [ComposerChipView] = []
    /// The strip under the glass.
    package let strip = ComposerFlippedView()
    /// The typing line, on the strip's leading side ([C59]).
    package let typingLine = TypingLineView()
    /// The new-line hint, Slack's "Shift + Return to add a new line", on the strip's trailing side while there is text.
    package let returnHint = NSTextField(labelWithString: "")
    /// The card's own uploads running, which the upload pill shows.
    package var uploads: ComposerUploads? {
        didSet {
            guard uploads != oldValue else {
                return
            }
            refresh()
        }
    }
    /// The bar in the composer's place, if any.
    package private(set) var replacement: (any ComposerReplacementBar)?
    /// The card's height the composer was last sized for, which caps its growth.
    private var cardHeight: CGFloat = 700
    /// The window's key notifications.
    private var keyObservers: [NotificationObservation] = []
    /// The reads of video chips' first frames.
    private let thumbnailTasks = ModelTasks()
    /// The text view's change and selection notifications.
    private var textObservers: [NotificationObservation] = []
    /// Whether the text view has the keyboard focus.
    private var textFocused = false
    /// The last measure, for the card's width and height it was taken at; any change of the composer's state or text
    /// drops it, so a keystroke measures the draft once.
    private var measured: (width: CGFloat, cardHeight: CGFloat, value: ComposerMeasure)?
    /// The glass height the host last sized the accessory for; the host lays out again only when it changes.
    private var reportedHeight: CGFloat?
    /// The attachments revision the chips show.
    private var shownAttachments: Int?
    /// The originals the reply row has named, by event, kept while they are reply targets (a few at most).
    private var knownReplies: [EventId: ComposerReplyPreview] = [:]
    /// The trust row's words, while the conversation says anything about trust.
    package private(set) var trustCopy: ComposerTrustCopy?
    /// The placeholder fitted to the text area's width, for the subject and purpose it was fitted for.
    private var fittedPlaceholder: (subject: ComposerSubject, purpose: ComposerPurpose, width: CGFloat, value: ComposerPlaceholder)?
    /// The Return key setting the hint shows, whether it shows the moderation reason's line instead, and its width.
    private var shownHint: (setting: ReturnKeySetting, reason: Bool, width: CGFloat)?
    /// The typing line's width.
    private var typingWidth: CGFloat = 0

    /// An empty composer surface following `formatting`, the app's formatting bar choice unless a test gives its own.
    package init(formatting: ComposerFormattingPreference = ComposerFormattingPreference()) {
        self.formatting = formatting
        let review = ContentLinkButton(title: L10n.timelineFixReviewDevices(), font: FabricFont.font(.composerFillQuote))
        let close = ComposerSymbolButton(symbol: SymbolUse(.xmark, 12), tint: .composerGlyph, label: L10n.composerTrustClose())
        trustReview = review
        trustClose = close
        trustRow = ComposerNoticeBand(
            kind: .trust, inset: ComposerLayout.textInset, image: FabricSymbol.image(SymbolUse(.exclamationmarkShield, 13)),
            font: FabricFont.font(.composerFillQuote), look: { ComposerSurfaceView.noticeLook(glyph: .metaText) }, review: review, close: close)
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 100))
        identifier = NSUserInterfaceItemIdentifier("fabric.design.bottom-accessory")
        glassContainer.spacing = 10
        let containerContent = ComposerFlippedView()
        containerContent.addSubview(glass)
        glassContainer.contentView = containerContent
        glass.cornerRadius = ComposerLayout.radius
        glass.style = .regular
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer")
        glass.contentView = content
        content.clicked = { [weak self] in
            self?.focusTextAtEnd()
        }
        addSubview(glassContainer)
        focusRing.isHidden = true
        addSubview(focusRing)
        buildContent()
        buildStrip()
        formatting.observe(self) { [weak self] in
            self?.refresh()
        }
    }

    /// Supplies the glass and warning colour roles of a composer band.
    private static func noticeLook(glyph: ColourRole) -> ComposerNoticeBand.Look {
        ComposerNoticeBand.Look(
            fill: FabricColor.color(.composerBand), rule: FabricColor.color(.composerEdge),
            glyph: FabricColor.color(glyph), text: FabricColor.color(.composerText))
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The text area, the placeholder, the tools, Send, the fill rows and the chip band inside the glass.
    private func buildContent() {
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        chipScroll.drawsBackground = false
        chipScroll.borderType = .noBorder
        chipScroll.hasVerticalScroller = true
        chipScroll.autohidesScrollers = true
        chipScroll.documentView = chipDocument
        placeholderField.lineBreakMode = .byClipping
        placeholderField.maximumNumberOfLines = 1
        placeholderField.hideFromVoiceOver()
        plusButton.target = self
        plusButton.action = #selector(openAddMenu(_:))
        carriedAddMenu.delegate = self
        plusButton.menu = carriedAddMenu
        plusButton.pressedRadius = ComposerLayout.cell / 2
        formattingButton.target = self
        formattingButton.action = #selector(toggleFormatting(_:))
        emojiButton.target = self
        emojiButton.action = #selector(openEmoji(_:))
        mentionButton.target = self
        mentionButton.action = #selector(insertMention(_:))
        commandsButton.target = self
        commandsButton.action = #selector(insertCommand(_:))
        moreToolsButton.target = self
        moreToolsButton.action = #selector(openMoreTools(_:))
        sendButton.target = self
        sendButton.action = #selector(sendClicked(_:))
        sendButton.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-send")
        sendButton.setVoiceOverLabel(L10n.composerSend())
        replyRow.close.target = self
        replyRow.close.action = #selector(cancelReply(_:))
        pollRow.close.target = self
        pollRow.close.action = #selector(cancelPoll(_:))
        pollRow.choiceChanged = { [weak self] index, text in self?.composer?.setPollChoice(index, text) }
        pollRow.choiceRemoved = { [weak self] index in self?.composer?.removePollChoice(index) }
        pollRow.optionChosen = { [weak self] option in self?.composer?.choosePollOption(option) }
        pollRow.returnPressed = { [weak self] in self?.sendClicked(nil) }
        pollRow.escapePressed = { [weak self] in self?.composer?.cancelPoll() }
        trustReview.target = self
        trustReview.action = #selector(reviewTrust(_:))
        trustClose.target = self
        trustClose.action = #selector(closeTrust(_:))
        body.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-body")
        for view in [body, trustRow, noticeRow, replyRow, pollRow, formattingRow, textScroll, placeholderField, chipScroll, plusDisc, plusButton, formattingButton, emojiButton,
            mentionButton, toolRule, commandsButton, moreToolsButton, sendButton, edge] as [NSView]
        {
            content.addSubview(view)
        }
    }

    /// The strip's two labels.
    private func buildStrip() {
        strip.identifier = NSUserInterfaceItemIdentifier("fabric.part.typing-strip")
        returnHint.lineBreakMode = .byClipping
        returnHint.hideFromVoiceOver()
        returnHint.alignment = .right
        strip.addSubview(typingLine)
        strip.addSubview(returnHint)
        addSubview(strip)
    }

    // MARK: Binding

    /// Shows `composer`: its text view goes into the glass and its changes redraw the surface.
    package func bind(_ composer: ComposerController?) {
        ShortcutBindings.shared.observe(self) { [weak self] in self?.refresh() }
        if let previous = self.composer, previous !== composer {
            if previous.observer === self {
                previous.observer = nil
            }
            if previous.textView.enclosingScrollView === textScroll {
                textScroll.documentView = nil
            }
            previous.textView.focusChanged = { _ in }
            previous.textView.contentChanged = {}
            previous.textView.formatsChanged = {}
            if previous.textView.dropCard === dropCard {
                previous.textView.dropCard = nil
            }
        }
        self.composer = composer
        composer?.notEncrypted = subject.notEncrypted
        textObservers.forEach { $0.cancel() }
        textObservers = []
        measured = nil
        shownHint = nil
        // The fitted placeholder also names the bound text view for VoiceOver, so a new text view needs it again.
        fittedPlaceholder = nil
        guard let composer else {
            textScroll.documentView = nil
            refresh()
            return
        }
        composer.observer = self
        let view = composer.textView
        view.spelling = formatting.spelling
        view.formatsChanged = { [weak self] in
            self?.refreshPlaceholderVisibility()
            self?.refreshFormatting()
        }
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = CGSize(width: 0, height: ComposerLayout.lineHeight)
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.insertionPointColor = FabricColor.color(.composerText)
        textScroll.documentView = view
        view.dropCard = dropCard
        observeKeyState(of: composer.window)
        observeText(of: view)
        refresh()
    }

    /// Names `subject`'s conversation in the placeholder.
    package func show(subject: ComposerSubject) {
        guard subject != self.subject else {
            return
        }
        self.subject = subject
        composer?.notEncrypted = subject.notEncrypted
        refresh()
    }

    /// Puts `bar` in the composer's place, size and glass, or brings the composer back with `nil`.
    package func showReplacement(_ bar: (any ComposerReplacementBar)?) {
        if let replacement, replacement !== bar {
            replacement.removeFromSuperview()
        }
        replacement = bar
        if let bar, !content.subviews.contains(where: { $0 === bar }) {
            content.addSubview(bar)
        }
        refresh()
    }

    /// Shows what the conversation says about the trust of the people in it (`ConversationTrustModel`): the trust row while
    /// it says anything, nothing while it is quiet.
    package func showTrust(_ trust: ConversationTrust) {
        let copy = ComposerTrustCopy(trust)
        guard copy != trustCopy || (copy == nil) != trustRow.isHidden else {
            return
        }
        trustCopy = copy
        if let copy {
            let action =
                copy.offersReview
                ? L10n.timelineFixReviewDevices()
                : copy.offersVerifyThisMac ? L10n.timelineVerifyThisMac() : copy.showsPeople.isEmpty ? nil : L10n.composerTrustShowPeople()
            trustRow.show(copy.sentence, help: copy.help, actionTitle: action, dismissible: copy.closable)
        }
        refresh()
    }

    /// Shows who of `members` is typing in the typing line ([C59]); none empties it. The strip keeps its height either
    /// way, so nothing moves when the line comes and goes.
    package func showTyping(_ members: [TypingMember]) {
        typingLine.show(members)
        typingWidth = typingLine.preferredWidth
        needsLayout = true
    }

    /// The card's transcript changed: a reply row waiting for its original, or showing one that changed (deleted,
    /// decrypted), reads it again.
    package func replyPreviewMayHaveChanged() {
        guard let target = replyTarget else {
            return
        }
        showReply(target)
    }

    /// The reply row reads `target`'s original from the host; a `.waiting` answer for an original the row has already
    /// named keeps what it named, since the original is known even when it left the transcript's window (a reply
    /// started from a search result or permalink, then the jump to the latest; scrolling far back).
    private func showReply(_ target: ComposerReplyTarget) {
        var preview = replyPreview(target.event)
        if preview == .waiting {
            preview = knownReplies[target.event] ?? .waiting
        } else {
            if knownReplies.count >= 32 {
                knownReplies = [:]
            }
            knownReplies[target.event] = preview
        }
        replyRow.show(preview, inThread: target.inThread)
    }

    /// Shows or hides the formatting bar (Aa) in every composer that follows the same choice.
    package func setFormattingShown(_ shown: Bool) {
        formatting.shown = shown
        refresh()
    }

    /// The accessory's height in a card `cardHeight` tall: the glass and the 20 pt under it.
    package func accessoryHeight(cardHeight: CGFloat) -> CGFloat {
        self.cardHeight = cardHeight
        let glass = measure(width: bounds.width).glassHeight
        reportedHeight = glass
        return glass + ComposerLayout.bottomInset
    }

    // MARK: State

    /// The fill rows the composer's state shows, top to bottom.
    package var fillRows: [ComposerFillRow] {
        guard let composer, replacement == nil else {
            return []
        }
        var rows: [ComposerFillRow] = []
        if trustCopy != nil {
            rows.append(.trust(lines: trustRow.lines(forWidth: max(bounds.width - 2 * ComposerLayout.sideInset, 1))))
        }
        if composer.notice != nil {
            rows.append(.notice(lines: noticeRow.lines(forWidth: max(bounds.width - 2 * ComposerLayout.sideInset, 1))))
        }
        if replyTarget != nil {
            rows.append(.reply)
        }
        if let poll = composer.pollDraft {
            rows.append(.poll(fields: poll.choices.count))
        } else if formattingShown {
            // The poll editor hides the tools, Aa's bar with them (C44).
            rows.append(.formatting)
        }
        return rows
    }

    /// What Send and the Return hint follow.
    package var sendability: ComposerSendability {
        guard let composer else {
            return ComposerSendability(text: "", chips: 0, tooLargeChips: 0, editing: false, windowIsKey: keyState == .key)
        }
        let editing: Bool
        if case .edit = composer.model.mode { editing = true } else { editing = false }
        if composer.pollDraft != nil {
            // The poll editor sends once there is a question and two choices (C44): the question stands for the text.
            return ComposerSendability(
                text: composer.pollToStart?.question ?? "", chips: 0, tooLargeChips: 0, editing: editing, windowIsKey: keyState == .key)
        }
        return ComposerSendability(text: composer.textView.string, chips: composer.attachments.count, tooLargeChips: 0, editing: editing, windowIsKey: keyState == .key)
    }

    /// What the reply row answers: a rich reply's target, or the root of the thread the conversation's composer writes
    /// into after Reply in Thread (a thread card's own composer names its thread in its card, so it has no row).
    private var replyTarget: ComposerReplyTarget? {
        guard let composer, replacement == nil else {
            return nil
        }
        switch composer.model.mode {
        case .reply(let event, _):
            return ComposerReplyTarget(event: event, inThread: false)
        case .thread(let root):
            guard case .main = composer.model.timeline else {
                return nil
            }
            return ComposerReplyTarget(event: root, inThread: true)
        case .new, .edit:
            return nil
        }
    }

    /// What the placeholder says for the composer's state: "Reply…" wherever Return sends a reply, in a thread or to a
    /// message.
    private var purpose: ComposerPurpose {
        guard let composer else {
            return .message
        }
        if composer.pollDraft != nil {
            return .pollQuestion
        }
        switch composer.model.mode {
        case .reply, .thread:
            return .reply
        case .new, .edit:
            break
        }
        if case .thread = composer.model.timeline {
            return .reply
        }
        return .message
    }

    /// The composer changed: redraws everything it shows. The work is what the change needs: chips are rebuilt (and
    /// their files read) only when the attachments changed, the draft is measured once, and the host lays the card out
    /// again only when the glass's height changed.
    private func refresh() {
        measured = nil
        guard let composer else {
            needsLayout = true
            return
        }
        if let notice = composer.notice {
            noticeRow.show(notice.text)
        }
        if let uploads {
            uploadPill.show(uploads)
        }
        if let target = replyTarget {
            showReply(target)
        }
        if let poll = composer.pollDraft {
            pollRow.show(poll)
        }
        if shownAttachments != composer.attachmentsRevision {
            shownAttachments = composer.attachmentsRevision
            rebuildChips(composer.attachments)
        }
        let sends = sendability.sends
        sendButton.isTinted = sends
        if !composer.textView.isHiddenOrHasHiddenAncestor {
            textFocused = composer.window?.firstResponder === composer.textView
        }
        refreshFormatting()
        refreshCommands()
        formattingButton.isUnderlined = formattingShown
        formattingButton.toolTip = formattingShown ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
        formattingButton.setVoiceOverLabel(formattingButton.toolTip)
        edge.focused = textFocused
        let setting = composer.textView.returnSetting
        let reason = !subject.notEncrypted && composer.pollDraft == nil && SlashCommandParser.carriesModerationReason(composer.textView.string)
        if shownHint?.setting != setting || shownHint?.reason != reason {
            let hint = ReturnHint(
                setting: setting,
                plain: ComposerShortcuts.keyName(for: ComposerShortcuts.send),
                shifted: ComposerShortcuts.keyName(for: ComposerShortcuts.newLine))
            let text = reason ? Self.reasonText() : Self.hintText(hint)
            returnHint.attributedStringValue = text
            sendButton.toolTip = hint.sendKey.isEmpty ? L10n.composerSend() : L10n.composerSendTooltip(key: hint.sendKey)
            composer.textView.setAccessibilityHelp(reason ? L10n.moderationReasonNotEncrypted() : hint.text)
            shownHint = (setting, reason, stripWidth(of: text))
        }
        needsLayout = true
        let glass = measure(width: bounds.width).glassHeight
        if glass != reportedHeight {
            statistics.hostLayouts &+= 1
            heightChanged()
        }
    }

    /// A strip label's width: its text's width rounded up, plus 4 pt.
    private func stripWidth(of text: NSAttributedString) -> CGFloat {
        text.size().width.rounded(.up) + 4
    }

    /// The formatting bar's pressed cells for the selection, greyed while the text field lacks the focus, and the box's
    /// edge, darker while the field has the focus.
    private func refreshFormatting() {
        edge.focused = textFocused
        guard formattingShown, let view = composer?.textView else {
            return
        }
        formattingRow.show(active: view.formatsCoveringSelection(), focused: textFocused)
    }

    /// Commands, as Slack's: offered in an empty box, and greyed and disabled once the box holds anything, since a
    /// command starts a message (`composer/022`, `023`, `024`, `034`).
    private func refreshCommands() {
        let empty = composer?.textView.string.isEmpty ?? true
        guard commandsButton.isEnabled != empty else {
            return
        }
        commandsButton.isEnabled = empty
        commandsButton.tint = empty ? .composerGlyph : .composerGlyphIdle
    }

    /// The placeholder hides under text, including marked text, or a block on the empty first paragraph.
    private func refreshPlaceholderVisibility() {
        let view = composer?.textView
        placeholderField.isHidden = replacement != nil || view?.string.isEmpty == false || view?.paragraphBlock(at: 0) != nil
    }

    /// Rebuilds the chips for the attachments, which changed: a chip already shown for the same attachment is kept with
    /// its thumbnail; a new chip reads its file's size once and its thumbnail off the main actor.
    private func rebuildChips(_ attachments: [ComposerAttachment]) {
        var kept: [ComposerAttachment: [ComposerChipView]] = [:]
        for chip in chips {
            kept[chip.attachment, default: []].append(chip)
        }
        chips.forEach { $0.removeFromSuperview() }
        chips = attachments.enumerated().map { index, attachment in
            let chip: ComposerChipView
            if let reused = kept[attachment]?.first {
                kept[attachment]?.removeFirst()
                chip = reused
            } else {
                statistics.chipReads &+= 1
                let content = ComposerChipContent(attachment: attachment, size: fileSize)
                chip = ComposerChipView(content: content, attachment: attachment, image: nil)
                if content.isVisual {
                    let read = thumbnail
                    let length = videoLength
                    thumbnailTasks.spawn { [weak chip] in
                        let image = await read(attachment)
                        var seconds: Double?
                        if content.isVideo, case .file(let url) = attachment {
                            seconds = await length(url)
                        }
                        chip?.showImage(image.map { NSImage(cgImage: $0, size: .zero) })
                        chip?.showLength(seconds)
                    }
                }
            }
            chip.remove.tag = index
            chip.remove.target = self
            chip.remove.action = #selector(removeChip(_:))
            return chip
        }
        chips.forEach(chipDocument.addSubview)
    }

    /// The new-line hint as Slack writes it, "**Shift + Return** to add a new line": the whole line in the role's one grey,
    /// the key name bold.
    package static func hintText(_ hint: ReturnHint) -> NSAttributedString {
        let font = FabricFont.font(.returnHint)
        let text = NSMutableAttributedString(string: hint.text, attributes: [.font: font, .foregroundColor: FabricColor.color(.composerGlyph)])
        let bold = FabricFont.font(size: font.pointSize, weight: .bold, design: .standard)
        for range in hint.keyRanges {
            text.addAttribute(.font, value: bold, range: range)
        }
        return text
    }

    /// The line that takes the Return hint's place while a `/kick`, `/ban` or `/unban` with a reason is typed in an
    /// encrypted conversation: "The reason is not encrypted.", in the hint's font and grey.
    package static func reasonText() -> NSAttributedString {
        NSAttributedString(
            string: L10n.moderationReasonNotEncrypted(), attributes: [.font: FabricFont.font(.returnHint), .foregroundColor: FabricColor.color(.composerGlyph)])
    }

    // MARK: Layout

    /// The box's height and layout at `width` for the composer's state, measured once per change of the state or the
    /// text and kept for the layout that follows. The draft is read in place, never copied, and laid out at most once.
    private func measure(width: CGFloat) -> ComposerMeasure {
        if let measured, measured.width == width, measured.cardHeight == cardHeight {
            return measured.value
        }
        let value = freshMeasure(width: width)
        measured = (width, cardHeight, value)
        return value
    }

    /// `measure(width:)` without the kept value.
    private func freshMeasure(width: CGFloat) -> ComposerMeasure {
        let glassWidth = max(width - 2 * ComposerLayout.sideInset, 0)
        if let replacement {
            return ComposerMeasure(glassHeight: replacement.barHeight(forWidth: glassWidth), textHeight: ComposerLayout.lineHeight, chipRows: 0)
        }
        let textWidth = ComposerLayout.textWidth(glassWidth: glassWidth)
        let chipRows = ComposerChipContent.rows(of: chips.map(\.content), width: max(textWidth, 1))
        guard let view = composer?.textView, let text = view.storage, text.length > 0, textWidth > 0 else {
            let height = ComposerLayout.glassHeight(lines: 1, fillRows: fillRows, chipRows: chipRows, cardHeight: cardHeight)
            return ComposerMeasure(glassHeight: height.glass, textHeight: ComposerLayout.lineHeight, chipRows: chipRows)
        }
        statistics.textMeasures &+= 1
        if !ComposerInlineCode.ranges(in: text, paragraph: NSRange(location: 0, length: text.length)).isEmpty {
            let fixed = ComposerLayout.glassHeightWithoutText(fillRows: fillRows, chipRows: chipRows)
            let minimum = ComposerLayout.lineHeight
            let available = max(cardHeight * ComposerLayout.capShare - fixed, minimum)
            let textHeight = min(max(view.laidOutHeight(width: textWidth).rounded(.up), minimum), available)
            return ComposerMeasure(glassHeight: fixed + textHeight, textHeight: textHeight, chipRows: chipRows)
        }
        let lines = Self.lines(of: text, width: textWidth)
        let height = ComposerLayout.glassHeight(lines: lines, fillRows: fillRows, chipRows: chipRows, cardHeight: cardHeight)
        return ComposerMeasure(glassHeight: height.glass, textHeight: CGFloat(height.visibleLines) * ComposerLayout.lineHeight, chipRows: chipRows)
    }

    /// The 22 pt lines `text` takes at `width`.
    private static func lines(of text: NSAttributedString, width: CGFloat) -> Int {
        guard text.length > 0, width > 0 else {
            return 1
        }
        let height = text.boundingRect(with: CGSize(width: width, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let trailingBreak = text.string.last?.isNewline == true ? 1 : 0
        return max(Int((height / ComposerLayout.lineHeight - 0.01).rounded(.up)) + trailingBreak, 1)
    }

    /// Places the glass, its content and the strip.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let measured = measure(width: width)
        let glassWidth = max(width - 2 * ComposerLayout.sideInset, 0)
        let glassHeight = measured.glassHeight
        let glassFrame = CGRect(x: ComposerLayout.sideInset, y: bounds.height - ComposerLayout.bottomInset - glassHeight, width: glassWidth, height: glassHeight)
        glassContainer.frame = glassFrame
        glass.frame = CGRect(origin: .zero, size: glassFrame.size)
        edge.frame = CGRect(origin: .zero, size: glassFrame.size)
        focusRing.frame = glassFrame.insetBy(dx: -ComposerFocusRingView.halo, dy: -ComposerFocusRingView.halo)
        focusRing.isHidden = !(keyboardFocused && textFocused) || replacement != nil
        edge.ring = !focusRing.isHidden
        strip.frame = CGRect(
            x: 0, y: bounds.height - ComposerLayout.stripBottom - ComposerLayout.stripHeight, width: width, height: ComposerLayout.stripHeight)
        body.frame = CGRect(origin: .zero, size: glassFrame.size)
        layoutUploadPill(glassFrame: glassFrame)
        let tools: [NSView] = [textScroll, plusDisc, plusButton, formattingButton, emojiButton, mentionButton, toolRule, commandsButton, moreToolsButton, sendButton]
        if let replacement {
            (tools + [trustRow, noticeRow, replyRow, formattingRow, placeholderField, chipScroll]).forEach { $0.isHidden = true }
            replacement.isHidden = false
            replacement.frame = CGRect(origin: .zero, size: glassFrame.size)
            strip.isHidden = true
            return
        }
        strip.isHidden = false
        tools.forEach { $0.isHidden = false }
        layoutTools(glassWidth: glassWidth, glassHeight: glassHeight)
        if composer?.pollDraft != nil {
            // The poll editor hides + and the tools; Send stays (C44).
            [plusDisc, plusButton, formattingButton, emojiButton, mentionButton, toolRule, commandsButton, moreToolsButton].forEach { $0.isHidden = true }
        }
        layoutText(measured, glassWidth: glassWidth, glassHeight: glassHeight)
        layoutStrip(width: width)
    }

    /// The tool row along the bottom of the box: + 9 pt in, then Aa, Emoji and Mention 4 pt apart, a rule with 8 pt either
    /// side, Commands; in a narrow box Slack's "⋯" right after Mention instead of the rule and Commands; Send 6 pt from the
    /// trailing edge.
    private func layoutTools(glassWidth: CGFloat, glassHeight: CGFloat) {
        let centre = glassHeight - ComposerLayout.toolRowHeight / 2
        let overflowing = ComposerLayout.toolsOverflow(glassWidth: glassWidth)
        let places = ComposerLayout.toolCells(overflowing: overflowing)
        let side = ComposerLayout.cell
        let plus = CGRect(x: places.cells[0], y: centre - side / 2, width: side, height: side)
        plusDisc.frame = plus
        plusButton.frame = plus
        for (index, tool) in [formattingButton, emojiButton, mentionButton, overflowing ? moreToolsButton : commandsButton].enumerated() {
            tool.frame = CGRect(x: places.cells[index + 1], y: centre - side / 2, width: side, height: side)
        }
        toolRule.isHidden = overflowing
        commandsButton.isHidden = overflowing
        moreToolsButton.isHidden = !overflowing
        if let rule = places.rules.first {
            toolRule.frame = CGRect(x: rule, y: centre - ComposerLayout.rule.height / 2, width: ComposerLayout.rule.width, height: ComposerLayout.rule.height)
        }
        sendButton.frame = CGRect(
            x: ComposerLayout.sendLeading(glassWidth: glassWidth), y: centre - ComposerLayout.sendSize.height / 2, width: ComposerLayout.sendSize.width,
            height: ComposerLayout.sendSize.height)
        let placed: [NSView] = [plusDisc, plusButton, formattingButton, emojiButton, mentionButton, overflowing ? moreToolsButton : commandsButton, sendButton]
        LayoutMirror(width: glassWidth, direction: userInterfaceLayoutDirection).apply(to: placed + (places.rules.isEmpty ? [] : [toolRule]))
    }

    /// The bands, the text area, the placeholder and the chip band.
    private func layoutText(_ measured: ComposerMeasure, glassWidth: CGFloat, glassHeight: CGFloat) {
        let fills = fillRows
        var y: CGFloat = 0
        for (row, view) in [
            (ComposerFillRow.trust(lines: 2), trustRow as NSView), (.notice(lines: 1), noticeRow), (.reply, replyRow), (.poll(fields: 0), pollRow),
            (.formatting, formattingRow),
        ] {
            guard let present = fills.first(where: { Self.sameKind($0, row) }) else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = CGRect(x: 0, y: y, width: glassWidth, height: present.height)
            y += present.height
        }
        let textFrame = CGRect(
            x: ComposerLayout.textInset, y: ComposerLayout.textTop(under: fills), width: ComposerLayout.textWidth(glassWidth: glassWidth),
            height: measured.textHeight)
        textScroll.frame = textFrame
        if let view = composer?.textView {
            let width = textScroll.contentSize.width
            if view.frame.width != width {
                view.frame.size.width = width
            }
            if view.minSize.height != textFrame.height {
                view.minSize = CGSize(width: 0, height: textFrame.height)
            }
            if view.frame.height < textFrame.height {
                view.frame.size.height = textFrame.height
            }
        }
        layoutPlaceholder(in: textFrame)
        let chipBand = ComposerLayout.chipBandHeight(chipRows: measured.chipRows)
        chipScroll.isHidden = chips.isEmpty
        if !chipScroll.isHidden {
            let bandWidth = ComposerLayout.textWidth(glassWidth: glassWidth)
            chipScroll.frame = CGRect(x: ComposerLayout.textInset - 6, y: textFrame.maxY + ComposerLayout.textAboveChips - 6, width: bandWidth + 12, height: chipBand + 6)
            var x: CGFloat = 6
            var rowTop: CGFloat = 6
            for chip in chips {
                let size = chip.content.size
                if x > 6, x + size.width > bandWidth + 6 {
                    x = 6
                    rowTop += ComposerLayout.chipHeight + ComposerLayout.chipGap
                }
                chip.frame = CGRect(origin: CGPoint(x: x, y: rowTop), size: size)
                x += size.width + ComposerLayout.chipGap
            }
            chipDocument.frame = CGRect(x: 0, y: 0, width: bandWidth + 12, height: rowTop + ComposerLayout.chipHeight)
            LayoutMirror(width: bandWidth + 12, direction: userInterfaceLayoutDirection).apply(to: chips)
        }
    }

    /// Slack's upload pill, centred above the box with its bottom 14 pt above the box's top edge, over the list, while the
    /// card's own uploads run; it lies in the host's `overlayHost`, above the list and the surface.
    private func layoutUploadPill(glassFrame: CGRect) {
        guard let host = overlayHost, uploads != nil, replacement == nil, !isHiddenOrHasHiddenAncestor else {
            uploadPill.isHidden = true
            return
        }
        uploadPill.isHidden = false
        let width = uploadPill.width(limit: glassFrame.width)
        let local = CGRect(
            x: (glassFrame.midX - width / 2).rounded(), y: glassFrame.minY - ComposerUploadPill.gapAboveBox - ComposerUploadPill.height, width: width,
            height: ComposerUploadPill.height)
        uploadPill.frame = host.convert(convert(local, to: nil), from: nil)
    }

    /// A hidden surface hides its pill.
    override package func viewDidHide() {
        super.viewDidHide()
        uploadPill.isHidden = true
    }

    /// A surface shown again places its pill again.
    override package func viewDidUnhide() {
        super.viewDidUnhide()
        needsLayout = true
    }

    /// Whether two fill rows are the same row.
    private static func sameKind(_ lhs: ComposerFillRow, _ rhs: ComposerFillRow) -> Bool {
        switch (lhs, rhs) {
        case (.trust, .trust), (.notice, .notice), (.reply, .reply), (.poll, .poll), (.formatting, .formatting): true
        default: false
        }
    }

    /// The placeholder over the empty text area's first line, cut to its width.
    /// It is fitted again only when the conversation, the purpose or the width changed, never on a keystroke.
    private func layoutPlaceholder(in textFrame: CGRect) {
        refreshPlaceholderVisibility()
        let purpose = purpose
        if let fitted = fittedPlaceholder, fitted.subject == subject, fitted.purpose == purpose, fitted.width == textFrame.width {
            placeholder = fitted.value
        } else {
            let full = ComposerPlaceholder(subject: subject, purpose: purpose)
            placeholder = full.fitted(to: textFrame.width) { Self.placeholderText($0).size().width }
            fittedPlaceholder = (subject, purpose, textFrame.width, placeholder)
            placeholderField.attributedStringValue = Self.placeholderText(placeholder)
            composer?.textView.setAccessibilityPlaceholderValue(placeholder.spoken)
            composer?.textView.setAccessibilityLabel(placeholder.spoken)
        }
        // A label draws its text 2 pt inside its frame; the frame starts 2 pt early so the placeholder stands where typed
        // text starts.
        placeholderField.frame = CGRect(x: textFrame.minX - 2, y: textFrame.minY, width: textFrame.width + 4, height: ComposerLayout.lineHeight)
    }

    /// The placeholder drawn as Slack writes it, in `composerPlaceholder` at the text's 15 pt: "Message #design-review"
    /// with the "#" against the name for a room anyone can join; for a room people must be invited to or ask to join, the
    /// sidebar's lock glyph against the name instead; "Message Ava Chen" for a person.
    package static func placeholderText(_ placeholder: ComposerPlaceholder) -> NSAttributedString {
        let font = FabricFont.font(.composerText)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerLayout.lineHeight
        paragraph.maximumLineHeight = ComposerLayout.lineHeight
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: FabricColor.color(.composerPlaceholder), .paragraphStyle: paragraph,
            .baselineOffset: ComposerTypography.centring(font, inLine: ComposerLayout.lineHeight),
        ]
        let text = NSMutableAttributedString(string: placeholder.lead, attributes: attributes)
        if placeholder.name != nil {
            text.append(NSAttributedString(string: " ", attributes: attributes))
        }
        switch placeholder.glyph {
        case .number where placeholder.name != nil:
            text.append(NSAttributedString(string: "#", attributes: attributes))
        case .lock where placeholder.name != nil:
            if let image = FabricSymbol.image(SymbolUse(.lock, 12)) {
                let attachment = NSTextAttachment()
                attachment.image = Self.tinted(image)
                attachment.bounds = CGRect(x: 0, y: -1, width: attachment.image?.size.width ?? 0, height: attachment.image?.size.height ?? 0)
                let glyphText = NSMutableAttributedString(attachment: attachment)
                glyphText.addAttributes(attributes, range: NSRange(location: 0, length: glyphText.length))
                text.append(glyphText)
            }
        default:
            break
        }
        if let name = placeholder.name {
            text.append(NSAttributedString(string: name, attributes: attributes))
        }
        if let suffix = placeholder.suffix {
            text.append(NSAttributedString(string: " " + suffix, attributes: attributes))
        }
        return text
    }

    /// The glyph with 2 pt after it, tinted in the placeholder's colour.
    private static func tinted(_ symbol: NSImage) -> NSImage {
        let size = CGSize(width: symbol.size.width + 2, height: symbol.size.height)
        return NSImage(size: size, flipped: false) { _ in
            FabricColor.color(.composerPlaceholder).set()
            let rect = CGRect(x: 0, y: 0, width: symbol.size.width, height: symbol.size.height)
            symbol.draw(in: rect)
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    /// The typing line from the box's leading edge; the new-line hint, shown while there is text Return would send and
    /// hidden when it would come within 16 pt of the typing line, placed as Slack places it: its ink ends 1.5 pt inside
    /// Send's trailing edge and sits on a baseline 16.5 pt under the box (`composer/022`, `composer/034`).
    private func layoutStrip(width: CGFloat) {
        let inner = max(width - 2 * ComposerLayout.sideInset, 0)
        let hintWidth = shownHint?.width ?? 0
        let font = FabricFont.font(.returnHint)
        let hintFrame = ComposerLayout.hintFrame(width: hintWidth, glassWidth: inner, ascender: font.ascender, lineHeight: font.ascender - font.descender)
        // The reason's line says what the server can read, so it never gives way to the typing line, which is cut instead.
        let reason = shownHint?.reason == true
        let availableTypingWidth = reason ? max(hintFrame.minX - ComposerLayout.sideInset - 16, 0) : inner
        let typingWidth = min(typingWidth, availableTypingWidth)
        typingLine.frame = CGRect(x: ComposerLayout.sideInset, y: 0, width: typingWidth, height: ComposerLayout.stripHeight)
        let sendability = sendability
        let showsHint = sendability.sends && sendability.hasText && (reason || typingWidth == 0 || typingWidth + 16 + hintWidth <= inner)
        returnHint.isHidden = !showsHint
        returnHint.frame = hintFrame
        let mirror = LayoutMirror(width: width, direction: userInterfaceLayoutDirection)
        returnHint.alignment = mirror.rightToLeft ? .left : .right
        mirror.apply(to: [typingLine, returnHint])
    }

    // MARK: Actions

    /// The same control action a key can invoke, when the control is offered here.
    package func action(for command: ComposerControlCommand) -> (() -> Void)? {
        guard let composer, replacement == nil, !composer.textView.hasMarkedText(), !isHiddenOrHasHiddenAncestor else { return nil }
        if composer.pollDraft != nil {
            return pollAction(for: command)
        }
        switch command {
        case .toggleFormatting: return { [weak self] in self?.toggleFormatting(nil) }
        case .moreFormatting:
            return formattingRow.canOpenMore ? { [weak self] in self?.formattingRow.openMore(nil) } : nil
        case .moreTools:
            return moreToolsButton.isHidden ? nil : { [weak self] in self?.openMoreTools(nil) }
        case .emoji: return { [weak self] in self?.openEmoji(nil) }
        case .mention: return { [weak self] in self?.insertMention(nil) }
        case .slashCommands:
            return commandsButton.isEnabled ? { [weak self] in self?.insertCommand(nil) } : nil
        case .add: return { [weak self] in self?.openAddMenu(nil) }
        case .photos: return canChooseAttachments ? { [weak self] in self?.chooseAttachments(visual: true) } : nil
        case .stickers:
            return offersStickers ? { [weak self] in self?.stickersChosen(nil) } : nil
        case .location:
            return offersLocation ? { [weak self] in self?.locationChosen(nil) } : nil
        case .poll:
            return offersPoll ? { [weak self] in self?.pollChosen(nil) } : nil
        case .removeAttachment:
            guard let focused = composer.window?.firstResponder as? NSButton, chips.contains(where: { $0.remove === focused }) else { return nil }
            return { [weak self, weak focused] in
                if let focused { self?.removeChip(focused) }
            }
        case .reviewDevices:
            guard trustCopy != nil, trustCopy?.showsPeople.isEmpty != false, reviewDevices != nil else { return nil }
            return { [weak self] in self?.reviewTrust(nil) }
        case .showPeople:
            guard trustCopy?.showsPeople.isEmpty == false, showPeople != nil else { return nil }
            return { [weak self] in self?.reviewTrust(nil) }
        case .dismissTrust:
            return trustCopy?.closable == true ? { [weak self] in self?.closeTrust(nil) } : nil
        case .cancelPoll, .pollOptions, .pollDisclosed, .pollUndisclosed, .pollMultipleAnswers, .removePollChoice, .sendPoll: return nil
        }
    }

    /// The controls available while the poll editor replaces the message box.
    private func pollAction(for command: ComposerControlCommand) -> (() -> Void)? {
        switch command {
        case .cancelPoll: return { [weak self] in self?.cancelPoll(nil) }
        case .pollOptions: return { [weak self] in self?.pollRow.options.performClick(nil) }
        case .pollDisclosed: return { [weak self] in self?.pollRow.optionChosen(.disclosed) }
        case .pollUndisclosed: return { [weak self] in self?.pollRow.optionChosen(.undisclosed) }
        case .pollMultipleAnswers: return { [weak self] in self?.pollRow.optionChosen(.multipleAnswers) }
        case .sendPoll:
            return composer?.pollToStart != nil ? { [weak self] in self?.composer?.send() } : nil
        case .removePollChoice:
            let focus = composer?.window?.firstResponder
            let control = (focus as? NSTextView)?.delegate
            let focusedTag = (focus as? NSButton)?.tag ?? (control as? NSTextField)?.tag
            guard let focusedTag, pollRow.removeButtons.contains(where: { $0.tag == focusedTag && !$0.isHidden }) else { return nil }
            return { [weak self] in self?.pollRow.choiceRemoved(focusedTag) }
        default: return nil
        }
    }

    /// Whether the Add menu or shortcut can open the sticker picker.
    private var offersStickers: Bool {
        guard let composer else { return false }
        return chooseSticker != nil && composer.model.capabilities.offers(.sticker) && !composer.model.roomRefuses(.sticker)
    }

    /// Whether the Add menu or shortcut can open location review.
    private var offersLocation: Bool {
        guard let composer else { return false }
        return shareLocation != nil && composer.model.capabilities.offers(.location) && !composer.model.roomRefuses(.message)
    }

    /// The Add menu: Photos… (photos and videos), Stickers where the host sends stickers, the account is offered them
    /// and the room's rules do not refuse its `m.sticker` (in an encrypted room, its `m.room.encrypted`), Files…, and
    /// Location where the host sends locations, the account is offered them and the room's rules do not refuse its
    /// `m.room.message` (DESIGN.md C57's gating; an unknown answer shows an item, and the server decides).
    package func addMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(addItem(L10n.composerAddPhotos(), .photoOnRectangle, #selector(addChosen(_:)), tag: 1))
        if offersStickers {
            menu.addItem(addItem(L10n.composerAddStickers(), .heartSquare, #selector(stickersChosen(_:))))
        }
        menu.addItem(addItem(L10n.composerAddFiles(), .doc, #selector(addChosen(_:))))
        if offersLocation {
            menu.addItem(addItem(L10n.composerAddLocation(), .location, #selector(locationChosen(_:))))
        }
        if offersPoll {
            let item = NSMenuItem(title: L10n.composerAddPoll(), action: #selector(pollChosen(_:)), keyEquivalent: "")
            item.target = self
            item.image = FabricSymbol.image(SymbolUse(.chartBarXaxis, 15))
            menu.addItem(item)
        }
        return menu
    }

    /// One item of the Add menu, its symbol 15 pt.
    private func addItem(_ title: String, _ symbol: SymbolName, _ action: Selector, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = FabricSymbol.image(SymbolUse(symbol, 15))
        item.tag = tag
        return item
    }

    /// Stickers: the host opens the sticker picker from the + circle.
    @objc private func stickersChosen(_ sender: NSMenuItem?) {
        if let composer {
            chooseSticker?(composer, plusButton)
        }
    }

    /// The Add menu the + carries as its `menu`, filled from `addMenu()` each time AppKit is about to show it: a right
    /// click on the +, and the acceptance driver's in-app backend, which reads and picks a menu a control carries and
    /// cannot reach one an action pops up (`MenuCapture`).
    private let carriedAddMenu = NSMenu()

    /// Whether the Add menu offers Poll: a host that starts polls, a conversation that exists, no edit in place and no poll
    /// already being written, an account offered polls, and a room whose rules do not refuse the poll start's type on the
    /// wire (C57: never a control the room cannot honour).
    package var offersPoll: Bool {
        guard sendPoll != nil, let composer, composer.model.room != nil, composer.pollDraft == nil, !composer.isEditing else {
            return false
        }
        return composer.model.capabilities.offers(.poll) && !composer.model.roomRefuses(.pollStart)
    }

    /// Poll: the composer becomes the poll editor.
    @objc private func pollChosen(_ sender: NSMenuItem?) {
        composer?.beginPoll()
    }

    /// The poll editor's ✕.
    @objc private func cancelPoll(_ sender: Any?) {
        composer?.cancelPoll()
    }

    /// Location: the host reads one position and shows it before sending.
    @objc private func locationChosen(_ sender: NSMenuItem?) {
        if let composer {
            shareLocation?(composer)
        }
    }

    /// + opens the Add menu from the circle, which shows its pressed fill while the menu is open (DESIGN.md 3.11.7).
    @objc private func openAddMenu(_ sender: Any?) {
        plusButton.isOn = true
        defer { plusButton.isOn = false }
        addMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: plusButton.bounds.height + 4), in: plusButton)
    }

    /// Photos… or Files…: the chosen files become chips; an account that may not upload is told why instead. The panel
    /// is a sheet on the composer's window, or, before the host has given the composer one, on the window the surface
    /// is in, whose Add menu was used.
    @objc private func addChosen(_ sender: NSMenuItem) {
        if let composer, !composer.mayAttach {
            composer.refuseAttachment()
            return
        }
        chooseAttachments(visual: sender.tag == 1)
    }

    /// Whether this surface can accept files from its Add menu or the upload command.
    package var canChooseAttachments: Bool {
        guard let composer, replacement == nil, !isHiddenOrHasHiddenAncestor else { return false }
        return composer.mayAttach && composer.textView.isEditable && composer.pollDraft == nil && !composer.model.roomRefuses(.message)
    }

    /// Stages the chooser's files as chips, through the same path as the Add menu.
    package func chooseAttachments(visual: Bool = false) {
        guard canChooseAttachments, let composer else { return }
        choose(visual, composer.window ?? FormKit.window(of: self)) { [weak composer] urls in
            guard let composer, !urls.isEmpty else { return }
            composer.attach(urls.map { .file($0) })
            composer.window?.makeFirstResponder(composer.textView)
        }
    }

    /// A click on the box outside its text and controls (its padding, the chip band's gaps, the reply or notice row's
    /// words) puts the caret at the end of the text, as Slack's box does, so a click anywhere in the box writes there.
    private func focusTextAtEnd() {
        guard let view = composer?.textView, replacement == nil, let window = composer?.window else {
            return
        }
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    }

    /// Aa shows or hides the formatting row.
    @objc private func toggleFormatting(_ sender: Any?) {
        setFormattingShown(!formattingShown)
    }

    /// Emoji opens the emoji picker from its cell, inserting at the caret (C50).
    @objc private func openEmoji(_ sender: Any?) {
        composer?.openEmojiPicker(from: emojiButton, preferences: formatting)
    }

    /// Mention inserts "@" at the caret, with a space before it after a word character, which opens the `@` panel.
    @objc private func insertMention(_ sender: Any?) {
        guard let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        let caret = view.selectedRange().location
        let before = caret > 0 ? (view.string as NSString).substring(with: NSRange(location: caret - 1, length: 1)) : ""
        let needsSpace = before.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) } ?? false
        view.insertText(needsSpace ? " @" : "@", replacementRange: view.selectedRange())
    }

    /// The overflow cell's menu: the tools a narrow box folds away, Commands, enabled while Commands would be.
    package func moreToolsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let commands = NSMenuItem(title: L10n.composerCommands(), action: #selector(insertCommand(_:)), keyEquivalent: "")
        commands.target = self
        commands.image = FabricSymbol.image(SymbolUse(.fabricSlashSquare, 15))
        commands.isEnabled = commandsButton.isEnabled
        menu.addItem(commands)
        return menu
    }

    /// The overflow cell opens its menu under the cell.
    @objc private func openMoreTools(_ sender: Any?) {
        moreToolsMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: moreToolsButton.bounds.height + 4), in: moreToolsButton)
    }

    /// Commands inserts "/" at the message's start, where commands are recognised, which opens the `/` panel.
    @objc private func insertCommand(_ sender: Any?) {
        guard let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        guard !view.string.hasPrefix("/") else {
            return
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("/", replacementRange: NSRange(location: 0, length: 0))
    }

    /// Send sends what Return would; while an input method is composing, it commits the composition first and sends the
    /// committed text (Return there only commits).
    @objc private func sendClicked(_ sender: Any?) {
        guard let composer else {
            return
        }
        if composer.textView.hasMarkedText() {
            composer.textView.commitComposition()
        }
        guard sendability.sends else {
            return
        }
        composer.send()
    }

    /// The trust row's link: Verify This Mac… while this Mac is not verified, Show People… while it lists people with devices
    /// they have not verified, Review Devices… otherwise.
    @objc private func reviewTrust(_ sender: Any?) {
        if trustCopy?.offersVerifyThisMac == true {
            verifyThisMac?()
        } else if let people = trustCopy?.showsPeople, !people.isEmpty {
            showPeople?(people)
        } else {
            reviewDevices?()
        }
    }

    /// The trust row's close control: the line about devices their owners have not verified goes at once, and the host
    /// remembers what it covered.
    @objc private func closeTrust(_ sender: Any?) {
        guard let copy = trustCopy, copy.closable else {
            return
        }
        showTrust(.quiet)
        closeTrustLine?(copy.covers)
    }

    /// The reply row's ✕.
    @objc private func cancelReply(_ sender: Any?) {
        composer?.cancelReply()
    }

    /// A chip's remove button.
    @objc private func removeChip(_ sender: NSButton) {
        composer?.removeAttachment(at: sender.tag)
    }

    /// A formatting cell does what its Format menu item does.
    @objc private func formatCell(_ sender: NSButton) {
        guard let view = composer?.textView, formattingRow.formats.indices.contains(sender.tag) else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        view.applyFormat(formattingRow.formats[sender.tag], sender: sender)
        refreshFormatting()
    }

    // MARK: Window

    /// Follows the text view's every change (marked text included, which the controller never hears of), its selection
    /// and its focus.
    private func observeText(of view: ComposerTextView) {
        textFocused = composer?.window?.firstResponder === view
        view.focusChanged = { [weak view, weak self] focused in
            // Hiding the glass resigns the field without anyone leaving it; the row is hidden with it and keeps the
            // focus it showed until the field really loses or gains the focus.
            self?.textFocused = focused || view?.isHiddenOrHasHiddenAncestor == true
            if view?.isHiddenOrHasHiddenAncestor != true {
                self?.keyboardFocused = focused && ComposerFocusSource.isKeyboard(self?.focusEvent())
            }
            self?.refreshFormatting()
        }
        view.contentChanged = { [weak self] in
            self?.refreshPlaceholderVisibility()
            self?.refreshFormatting()
            self?.refreshCommands()
        }
        textObservers = [
            NotificationObservation(center: .default, names: [NSTextView.didChangeSelectionNotification], object: view, delivery: .duringPost) { [weak self] in
                self?.refreshFormatting()
            },
        ]
        if let storage = view.storage {
            // Any edit of the storage, the composer's own loads and marked text included, makes the kept measure stale.
            textObservers.append(
                NotificationObservation(center: .default, names: [NSTextStorage.didProcessEditingNotification], object: storage, delivery: .duringPost) { [weak self] in
                    self?.measured = nil
                })
        }
    }

    /// Follows `window`'s key state, starting from the state it is in: a window on screen that is not key (an app
    /// launched in the background) shows Send untinted at once. A window not on screen has no key state to read and is
    /// drawn as a key window until it reports one.
    private func observeKeyState(of window: NSWindow?) {
        keyObservers.forEach { $0.cancel() }
        keyObservers = []
        guard let window else {
            return
        }
        if let state = readKeyState(window) {
            keyState = state
        }
        keyObservers = [
            NotificationObservation(center: .default, names: [NSWindow.didChangeOcclusionStateNotification], object: window, delivery: .duringPost) {
                [weak self, weak window] in
                // The window came on screen (or left it) after the composer was bound: read where it stands.
                guard let self, let window, let state = self.readKeyState(window) else {
                    return
                }
                self.keyState = state
            },
            NotificationObservation(center: .default, names: [NSWindow.didBecomeKeyNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.keyState = .key
            },
            NotificationObservation(center: .default, names: [NSWindow.didResignKeyNotification], object: window, delivery: .duringPost) {
                [weak self, weak window] in
                // Read where the window stands, as on screen changes: a suite copy that never becomes active reads as
                // key, so a sheet that took the key status while another app had the front cannot leave Send refused.
                guard let self else { return }
                self.keyState = window.flatMap { self.readKeyState($0) } ?? .notKey
            },
        ]
    }

    /// Returns once every visual chip's thumbnail has been read and shown, or found unreadable.
    package func thumbnailsSettled() async {
        await thumbnailTasks.settled()
    }

    /// A visual chip's thumbnail within 180 pixels, read on the concurrent executor so a large photo never stalls the
    /// main actor: a photo file's or pasted image's through the media decoder (only the thumbnail is decoded, with the
    /// image's orientation applied, and an image of too many pixels is refused unread), a video's first frame with its
    /// track's transform applied; `nil` when it can't be read.
    @concurrent nonisolated private static func readThumbnail(_ attachment: ComposerAttachment) async -> CGImage? {
        let input: ImageInput
        switch attachment {
        case .file(let url) where ComposerChipContent.isVideo(url):
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 180)
            return try? await generator.image(at: .zero).image
        case .file(let url):
            input = .file(url)
        case .image(let data, _):
            input = .data(data)
        }
        guard let target = try? TargetPixels(180), let decoded = try? await ImageDecoder.decode(input, target: target) else {
            return nil
        }
        switch decoded {
        case .still(let image): return image.image
        case .animated(let frames): return frames.first.image
        }
    }

    /// A video's length in seconds, read from its asset off the main actor; `nil` when it can't be read.
    @concurrent nonisolated private static func readLength(_ url: URL) async -> Double? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric else {
            return nil
        }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// The key state of `window` on screen, or `nil` while it is not on screen. A suite bundle that its run asks never to
    /// take the focus (`WindowScreenRequest`, which the machine queue and the acceptance runner set) never becomes
    /// active, so none of its windows ever becomes key; there a window on screen reads as key, so Send works as it does
    /// once a person clicked into the window.
    private static func keyState(of window: NSWindow) -> WindowKeyState? {
        guard window.isVisible else {
            return nil
        }
        return window.isKeyWindow || neverActive ? .key : .notKey
    }

    /// Whether this process is a suite bundle whose run asks it never to take the focus.
    private static let neverActive =
        Bundle.main.object(forInfoDictionaryKey: "FabricTestSuite") is String && !WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment)

    /// The default reading of a file's byte count.
    private static func defaultSize(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    /// The system's open panel as a sheet on `window`, for images and movies or any file (`FilePanels`); never a panel
    /// of its own, which AppKit would centre on the main display.
    private static func openPanel(visual: Bool, window: NSWindow?, chosen: @escaping @MainActor ([URL]) -> Void) {
        FilePanels.system.choose(.openFiles(visual: visual), on: window, chosen: chosen)
    }
}

/// The composer redraws whenever its controller changes.
extension ComposerSurfaceView: ComposerStateObserving {
    /// Redraws the surface for the composer's new state.
    package func composerStateChanged(_ composer: ComposerController) {
        guard composer === self.composer else {
            return
        }
        refresh()
    }

    /// The poll editor asked to start `poll`: the host starts it and answers the composer.
    package func composer(_ composer: ComposerController, startsPoll poll: PollStartDraft) {
        guard composer === self.composer, let sendPoll else {
            composer.pollNotStarted()
            return
        }
        sendPoll(composer, poll)
    }

    /// The glass on screen, through the composer's window.
    package func composerFrameOnScreen() -> NSRect? {
        guard let window = composer?.window, !glass.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        return window.convertToScreen(glass.convert(glass.bounds, to: nil))
    }
}

/// Photos…'s filter: only photos, videos and the folders that hold them can be chosen.
final class VisualFileFilter: NSObject, NSOpenSavePanelDelegate {
    /// Folders and photos and videos are enabled.
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || ComposerChipContent.isVisual(url)
    }
}

/// The work a composer surface did (ES-B5's surface half): what a keystroke may cost on the main actor.
nonisolated package struct ComposerSurfaceStatistics: Sendable, Equatable {
    /// Layouts of the draft's text to size the glass: its one-line width or its wrapped lines.
    package var textMeasures = 0
    /// Chips made, each reading its file's size once.
    package var chipReads = 0
    /// Times the host was asked to lay the card out again, each for a new glass height.
    package var hostLayouts = 0

    /// Counts from their parts.
    package init(textMeasures: Int = 0, chipReads: Int = 0, hostLayouts: Int = 0) {
        self.textMeasures = textMeasures
        self.chipReads = chipReads
        self.hostLayouts = hostLayouts
    }

    /// The work done since `earlier`.
    package func since(_ earlier: ComposerSurfaceStatistics) -> ComposerSurfaceStatistics {
        ComposerSurfaceStatistics(
            textMeasures: textMeasures - earlier.textMeasures, chipReads: chipReads - earlier.chipReads, hostLayouts: hostLayouts - earlier.hostLayouts)
    }
}

/// What the reply row answers: a message replied to, or the root of the thread the message goes into.
struct ComposerReplyTarget: Equatable {
    /// The message replied to, or the thread's root.
    let event: EventId
    /// Whether the message goes into `event`'s thread (Reply in Thread from the conversation) rather than replying to it.
    let inThread: Bool
}

/// The glass's measured layout.
struct ComposerMeasure {
    /// The glass's height.
    let glassHeight: CGFloat
    /// The part of the laid-out field visible before it scrolls.
    let textHeight: CGFloat
    /// The chip rows.
    let chipRows: Int
}

extension ComposerSurfaceView: NSMenuDelegate {
    /// Fills the Add menu the + carries with the items `addMenu()` offers now.
    package func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === carriedAddMenu else {
            return
        }
        let offered = addMenu()
        let items = offered.items
        offered.removeAllItems()
        menu.removeAllItems()
        items.forEach(menu.addItem)
    }
}
