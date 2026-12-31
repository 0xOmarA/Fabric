internal import FabricRichText
package import AppKit
package import FabricComponents
internal import AVKit
internal import FabricMedia
package import FabricCore
package import FabricPresentation
package import FabricSync
internal import FabricStrings
internal import FabricTextLayout

/// The composer at the foot of a card (DESIGN.md 3.11, [C55], [C56]): Slack's message box, a rounded rectangle (radius 12)
/// with a 1 pt edge, in line with the messages' avatars and 20 pt above the card's bottom, with the strip under it (the
/// typing line and the new-line hint while there is text).
///
/// One `NSGlassEffectContainerView` holds one regular `NSGlassEffectView`: Liquid Glass is the one way the box differs
/// from Slack's. Everything inside the glass is plain, top to bottom: the context bands (notice, reply),
/// text, attachments and a single tool row with inline formatting and Send at the far right. Send is drawn inside the glass, so it reads as part of the composer's one surface. A bar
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
    /// Room and thread headers show protection even after typing starts. Other
    /// surfaces still need their own indication beside the writing prompt.
    private let protectionInHeader: Bool
    /// Empty cards in a list share the same one-line field before and after focus.
    private let threadList: Bool
    private var expandEmptyReply = false
    /// Large drafts keep the transcript visible by putting the format choices in a native menu.
    private var restingTypography = ComposerTypography.standard
    /// Uses the mounted editor’s typography or the matching size for a resting reply.
    private var fieldTypography: ComposerTypography { composer?.textView.typography ?? restingTypography }
    /// Selects the layout for enlarged type even before this reply takes focus.
    private var usesLargeText: Bool { fieldTypography.pointSize >= 28 }
    /// Keep the tools with the field being edited, without changing the draft's height.
    package var formattingShown: Bool {
        resting == nil && (formatting.shown || selectionTools == .offered) && !usesLargeText
            && !showsReplyPrompt && formatting.editor(in: composer?.window) == nil
    }
    /// Selecting part of a draft can offer tools here without changing other
    /// composers or the person's saved choice. Aa can put them away again.
    private enum SelectionTools { case none, offered, dismissed }
    private var selectionTools = SelectionTools.none
    private var selectionReveal: ModelTask?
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
    package var fileSize: @MainActor (URL) -> Int64? {
        get { suppliedSize ?? Self.defaultSize }
        set { suppliedSize = newValue }
    }
    private var suppliedSize: (@MainActor (URL) -> Int64?)?
    /// The server's advertised maximum attachment size when known.
    package var attachmentLimit: () -> Int64? = { nil }
    /// Explains the advertised limit in the composer's existing notice band.
    package var attachmentLimitReason: (Int64) -> String = { _ in "" }
    /// Reads a window's key state: `nil` for a window not on screen, which has none to read; tests answer it.
    package var readKeyState: @MainActor (NSWindow) -> WindowKeyState? = ComposerSurfaceView.keyState(of:)
    /// The work the surface did, which ES-B5 counts per keystroke.
    package private(set) var statistics = ComposerSurfaceStatistics()
    /// Opens the panel that chooses files for Photos… and Files… as a sheet on the window it is given; tests answer it.
    package var choose: @MainActor (_ visual: Bool, _ window: NSWindow?, _ chosen: @escaping @MainActor ([URL]) -> Void) -> Void = ComposerSurfaceView.openPanel
    /// The surface's height changed: the host lays the card out again.
    package var heightChanged: @MainActor () -> Void = {}
    /// The blank first-message editor has become a new draft.
    var onFirstInput: (() -> Void)?
    /// Sends the account's location from the composer (the Add menu's Location, DESIGN.md C57); nil leaves Location out.
    package var shareLocation: (@MainActor (ComposerController) -> Void)?
    /// Opens the sticker picker for the composer from the view it springs from (the + circle); nil hides Stickers.
    package var chooseSticker: (@MainActor (ComposerController, NSView) -> Void)?
    /// Starts the poll the composer's poll editor wrote; the host answers the composer with `pollStarted()` or
    /// `pollNotStarted()`. Without it the Add menu offers no Poll.
    package var sendPoll: (@MainActor (ComposerController, PollStartDraft) -> Void)?

    /// The field glass and focus treatment shared by conversation and thread hosts.
    private let fieldChrome = ComposerFieldPalette.conversation()
    package var glassContainer: NSView { fieldChrome.container }
    /// The composer's one glass shape.
    package var glass: ComposerFieldBox { fieldChrome.glass }
    /// The backing plate under the editor and accessory bands.
    package var body: ComposerFieldPlate { fieldChrome.body }
    private let textScroll = ListScrollView()
    /// Slack's track beside a draft that runs past the editor's limit.
    private lazy var textTrack = ComposerTextTrack(following: textScroll)
    /// Whether the track showed at the last measure.
    private var trackShown = false
    /// The native editor's pass-through placeholder.
    package let placeholderField = ComposerPlaceholderLabel.overlay()
    /// The + circle's disc.
    private let plusDisc = ComposerFillView(fill: .composerAddFill, radius: ComposerLayout.cell / 2)
    /// The + button.
    package let plusButton = IconButton(image: IconOutline.attach.image(), tint: .iconButtonGlyph, label: L10n.tooltipAttach(), shape: .circle)
    /// Aa.
    package let formattingButton = IconButton(
        image: IconOutline.formatting.image(), tint: .iconButtonGlyph, label: L10n.composerFormatting(), tooltip: L10n.composerHideFormatting(), shape: .composer)
    package let mentionButton = IconButton(image: IconOutline.mention.image(), tint: .iconButtonGlyph, label: L10n.composerMention(), shape: .composer)
    package let emojiButton = IconButton(image: IconOutline.emoji.image(), tint: .iconButtonGlyph, label: L10n.composerEmoji(), shape: .composer)
    package var openDrafts: (() -> Void)?
    package var resumeReply: ((TimelineKey) -> Void)?
    package let draftsButton = IconButton(image: IconOutline.draftPencil.image(), tint: .composerFormatQuietGlyph,
                                         label: "Drafts", shape: .composer)
    package let setAsideButton = ContentLinkButton(title: L10n.composerSetDraftAside(), font: FabricFont.font(.composerFillQuote))
    /// A returned draft keeps its shortcut until the box empties. Writing a
    /// fresh message shouldn't introduce a new control on the first letter.
    private var resumedDraft = false
    /// The sidebar already reads this account's drafts. A pointer visit must
    /// neither load their contents again nor decide whether this button works.
    package var draftCounts: [TimelineKey: Int] = [:] {
        didSet {
            guard oldValue != draftCounts else { return }
            findOtherDrafts()
            updateDraftCount()
        }
    }
    private var otherDrafts: (count: Int, only: TimelineKey?) = (0, nil)
    private var replyToResume: TimelineKey?
    private var shownDraftCount: Int?
    /// The box's edge, over everything inside the glass.
    package var edge: ComposerFieldEdge { fieldChrome.edge }
    /// The keyboard focus ring round the box, outside the glass.
    package var focusRing: ComposerFocusRingView { fieldChrome.halo }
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
    package var sendButton: ComposerSendButton { usesLargeText ? labeledSendButton : arrowSendButton }
    /// Keep the same target as the conversation resolves while writing the first message.
    private let arrowSendButton = ComposerSendButton()
    /// The labeled send action at large text sizes.
    private let labeledSendButton = ComposerSendButton(labeled: true)
    package let noticeRow: ComposerNoticeBand
    /// Retries a failed draft read without leaving this composer.
    package let draftRetry: ContentLinkButton
    private lazy var resumeKey: EnterKeycapView = {
        let key = EnterKeycapView(title: L10n.composerResumeKey(), font: FabricFont.font(.composerFillQuote))
        key.colours = (FabricColor.color(.suggestionKeycap), FabricColor.color(.composerText), nil)
        return key
    }()
    private var offeringEarlierMessage = false
    /// The trust row: what the conversation says about the trust of the people in it, while it says anything.
    package let trustRow: ComposerNoticeBand
    /// The native link whose action is selected from the current trust statement.
    package let trustReview: ContentLinkButton
    /// Dismisses the line about devices their owners have not verified.
    package let trustClose: IconButton
    /// Review Devices… on the trust row was chosen: the host shows the first person whose identity changed.
    package var reviewDevices: (() -> Void)?
    /// The trust row's close control on the line about devices their owners have not verified, with the devices
    /// ("user|device") that line covered: the host remembers them and shows the conversation's trust again.
    package var closeTrustLine: ((Set<String>) -> Void)?
    /// Show People… on the trust row: lists the people with devices they have not verified in the Members tab.
    package var showPeople: (([UserId]) -> Void)?
    /// Verify This Mac… on the trust row, while this Mac is not verified.
    package var verifyThisMac: (() -> Void)?
    /// Progress uses the same strip in every editor, including replies inside the scrolling Threads list.
    package let uploadStatus = ComposerUploadStatus()
    /// The conversation card that takes files dropped on it, whose drags the bound message box passes on.
    package weak var dropCard: ConversationDropView? {
        didSet {
            composer?.textView.dropCard = dropCard
        }
    }
    package let replyRow = ComposerReplyRow()
    /// Key-view traversal must not create a poll editor in every ordinary message and reply box.
    package private(set) var installedPoll: ComposerPollEditorRow?
    /// The poll editor's band (C44), built on the first poll and kept for subsequent polls.
    package var pollRow: ComposerPollEditorRow {
        if let installedPoll { return installedPoll }
        let row = ComposerPollEditorRow()
        installedPoll = row
        row.isHidden = true
        row.close.target = self
        row.close.action = #selector(cancelPoll(_:))
        row.choiceChanged = { [weak self] index, text in self?.composer?.setPollChoice(index, text) }
        row.choiceRemoved = { [weak self] index in self?.composer?.removePollChoice(index) }
        row.optionChosen = { [weak self] option in self?.composer?.choosePollOption(option) }
        row.returnPressed = { [weak self] in self?.sendClicked(nil) }
        row.escapePressed = { [weak self] in self?.composer?.cancelPoll() }
        glass.contentView?.addSubview(row, positioned: .below, relativeTo: chipScroll)
        return row
    }

    private var installedFormatting: ComposerFormattingRow?
    /// Create the formatting controls only when first opened.
    package var formattingRow: ComposerFormattingRow {
        if let installedFormatting { return installedFormatting }
        let row = ComposerFormattingRow(
            target: self, action: #selector(formatCell(_:)), paragraphAction: #selector(paragraphStyleChosen(_:)), style: .inline)
        installedFormatting = row
        row.isHidden = true
        row.wantsLayer = true
        glass.contentView?.addSubview(row, positioned: .below, relativeTo: toolRule)
        return row
    }
    private let toolRule = ComposerFillView(fill: .composerRule, radius: 0)
    private var compactFormatting = false
    /// Current formatting action to describe when the pointer rests on the toggle.
    private var formattingHint: String?
    private let chipScroll = ComposerAttachmentBand()
    private let reviewFiles = ContentLinkButton(
        title: "", font: FabricFont.font(.composerFillQuote), trailingSymbol: SymbolUse(.chevronDown, 10, .medium))
    private var chipDocument: ComposerAttachmentBand.ChipDocument { chipScroll.chips }
    /// The chips shown, in order.
    package private(set) var chips: [ComposerChipView] = []
    /// The next layout may bring another Remove under a stationary pointer.
    private var lastRemoval: (index: Int, location: CGPoint)?
    /// The strip under the glass.
    package let strip = ComposerFlippedView()
    /// The typing line, on the strip's leading side ([C59]).
    package let typingLine = TypingLineView()
    /// The new-line hint, Slack's "Shift + Return to add a new line", on the strip's trailing side while there is text.
    package let returnHint = ComposerAccessoryText.hintLabel()
    /// Upload progress changes the status line without measuring the draft or resizing the transcript.
    package var uploads: ComposerUploads? {
        didSet {
            guard uploads != oldValue else { return }
            if let uploads {
                uploadStatus.show(uploads)
                // End the handoff from the submitted chips once a file is uploading.
                if showingSubmittedFiles { refresh() }
            }
            if uploads?.label != oldValue?.label { layoutStrip(width: bounds.width) }
        }
    }
    /// The bar in the composer's place, if any.
    package private(set) var replacement: (any ComposerReplacementBar)?
    /// The card's height the composer was last sized for, which caps its growth.
    private var cardHeight = ComposerFieldMetrics.defaultCardHeight
    /// The window's key notifications.
    private var keyObservers: [NotificationObservation] = []
    /// The reads of video chips' first frames.
    private let thumbnailTasks = ModelTasks()
    private let chipPreviews = ComposerChipPreviews()
    /// The text view's change and selection notifications.
    private var textObservers: [NotificationObservation] = []
    /// Whether the text view has the keyboard focus.
    private var textFocused = false {
        didSet {
            if textFocused != oldValue { needsLayout = true }
        }
    }
    /// The last measure, for the card's width and height it was taken at; any change of the composer's state or text
    /// drops it, so a keystroke measures the draft once.
    private var measured: (width: CGFloat, cardHeight: CGFloat, windowHeight: CGFloat?, value: ComposerMeasure)?
    /// The box's bottom edge above the surface's bottom edge: Slack's gap over the pane's edge, or a card's own.
    package var bottomInset: CGFloat = ComposerLayout.bottomInset {
        didSet {
            guard bottomInset != oldValue else {
                return
            }
            measured = nil
            needsLayout = true
        }
    }
    /// The box to the card's sides: the conversation's 20 pt (`ComposerLayout.sideInset`), or the thread card's 16 pt on
    /// the messages' gutter, as Slack's thread pane sets its message input.
    package var sideInset: CGFloat = ComposerLayout.sideInset {
        didSet {
            guard sideInset != oldValue else {
                return
            }
            measured = nil
            needsLayout = true
        }
    }
    /// The glass height the host last sized the accessory for; the host lays out again only when it changes.
    private var reportedHeight: CGFloat?
    /// The attachments revision the chips show.
    private var shownAttachments: Int?
    /// Keep the file names visible during preparation without counting them in the next draft.
    private var awaitingFile: TransactionId?
    private(set) var showingSubmittedFiles = false {
        didSet {
            guard oldValue != showingSubmittedFiles else { return }
            if !showingSubmittedFiles { awaitingFile = nil }
            chipScroll.alphaValue = showingSubmittedFiles ? 0.55 : 1
            reviewFiles.isEnabled = !showingSubmittedFiles
            for chip in chips {
                chip.remove.isEnabled = !showingSubmittedFiles
                chip.removeOverlay.isHidden = showingSubmittedFiles
            }
        }
    }
    /// The list has not yet drawn a file in this batch. Keep the names through that update.
    func fileRecorded(_ file: TransactionId, on timeline: TimelineModel) {
        guard showingSubmittedFiles, FormKit.window(of: self) != nil, timeline.holdsNewestRows else { return }
        awaitingFile = file
        timeline.whenRecordedFileDraws(file) { [weak self] in
            guard self?.awaitingFile == file else { return }
            self?.fileRowAppeared()
        }
    }

    /// Let the first file row take the place of the chips in the same frame, even if other files are still being prepared.
    func fileRowAppeared() {
        guard showingSubmittedFiles, let composer else { return }
        showingSubmittedFiles = false
        shownAttachments = composer.attachmentsRevision
        rebuildChips([])
        refresh()
    }

    /// The originals the reply row has named, by event, kept while they are reply targets (a few at most).
    private var knownReplies: [EventId: ComposerReplyPreview] = [:]
    /// The trust row's words, while the conversation says anything about trust.
    package private(set) var trustCopy: ComposerTrustCopy?
    /// The placeholder fitted to the text area's width, for the subject and purpose it was fitted for.
    private var fittedPlaceholder: (subject: ComposerSubject, purpose: ComposerPurpose, width: CGFloat, value: ComposerPlaceholder)?
    /// The Return key setting the hint shows, whether it shows the moderation reason's line instead, and its width.
    private var shownHint: (setting: ReturnKeySetting, reason: Bool, preparing: Int, block: ReturnHint.Block?, width: CGFloat)?
    /// The typing line's width.
    private var typingWidth: CGFloat = 0

    /// An empty composer surface following `formatting`, the app's formatting bar choice unless a test gives its own.
    package init(formatting: ComposerFormattingPreference = ComposerFormattingPreference(), protectionInHeader: Bool = false, threadList: Bool = false) {
        self.formatting = formatting
        self.protectionInHeader = protectionInHeader
        self.threadList = threadList
        let retry = ContentLinkButton(title: L10n.designTryAgain(), font: FabricFont.font(.composerFillQuote))
        draftRetry = retry
        noticeRow = ComposerNoticeBand(
            kind: .validation, inset: ComposerLayout.textInset,
            image: FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, ComposerNoticeBand.glyphSize)),
            font: FabricFont.font(.composerFillQuote), look: { ComposerSurfaceView.noticeLook(glyph: .warningGlyph) }, review: retry)
        let review = ContentLinkButton(title: L10n.timelineFixReviewDevices(), font: FabricFont.font(.composerFillQuote))
        let close = IconButton(symbol: SymbolUse(.xmark, 12), tint: .iconButtonGlyph, label: L10n.composerTrustClose(), shape: .composer)
        trustReview = review
        trustClose = close
        trustRow = ComposerNoticeBand(
            kind: .trust, inset: ComposerLayout.textInset, image: FabricSymbol.image(SymbolUse(.exclamationmarkShield, ComposerNoticeBand.glyphSize)),
            font: FabricFont.font(.composerFillQuote), look: { ComposerSurfaceView.noticeLook(glyph: .metaText) }, review: review, close: close)
        super.init(frame: CGRect(origin: .zero, size: ComposerFieldMetrics.initialSize))
        identifier = NSUserInterfaceItemIdentifier("fabric.design.bottom-accessory")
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
            glyph: FabricColor.color(glyph), text: FabricColor.color(.composerText), excerpt: FabricColor.color(.metaText))
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The text area, the placeholder, the tools, Send, the fill rows and the chip band inside the glass.
    private func buildContent() {
        textScroll.automaticallyAdjustsContentInsets = false
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        // The text's scroll shows on Slack's track (`ComposerTextTrack`), not on a scroller of its own.
        textScroll.hasVerticalScroller = false
        // Slack's composer tooltips stand above their buttons.
        tooltipPlacement = .above
        plusButton.slackTooltip = SlackTooltip(L10n.tooltipAttach(), subtitle: L10n.composerDoubleClickFiles(), delay: ComposerToolMotion.tooltipDelay)
        plusButton.target = self
        plusButton.action = #selector(openAddMenu(_:))
        carriedAddMenu.delegate = self
        plusButton.menu = carriedAddMenu
        plusButton.shape = .circle(side: ComposerLayout.cell)
        formattingButton.target = self
        formattingButton.pressedFill = .composerAddOpenFill
        formattingButton.action = #selector(toggleFormatting(_:))
        formattingButton.hoverFill = .listButtonHover
        emojiButton.slackTooltip = SlackTooltip(L10n.composerEmoji(), delay: ComposerToolMotion.tooltipDelay)
        emojiButton.drawsPlate = false
        emojiButton.hoverChanged = { [weak emojiButton] raised in
            if let emojiButton { ComposerToolMotion.emoji(emojiButton, raised: raised) }
        }
        mentionButton.slackTooltip = SlackTooltip(L10n.composerMention(), delay: ComposerToolMotion.tooltipDelay)
        mentionButton.target = self
        mentionButton.action = #selector(insertMention(_:))
        draftsButton.disabledAlpha = 1
        draftsButton.target = self
        draftsButton.action = #selector(showDrafts)
        setAsideButton.target = self
        setAsideButton.action = #selector(setAside(_:))
        emojiButton.target = self
        emojiButton.action = #selector(openEmoji(_:))
        for button in [arrowSendButton, labeledSendButton] {
            button.target = self
            button.action = #selector(sendClicked(_:))
            button.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-send")
            button.setVoiceOverLabel(L10n.composerSend())
        }
        replyRow.close.target = self
        replyRow.close.action = #selector(cancelReply(_:))
        pollQuestionLabel.identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-question-label")
        reviewFiles.target = self
        reviewFiles.action = #selector(showFileList(_:))
        reviewFiles.isHidden = true
        draftRetry.target = self
        draftRetry.action = #selector(retryDraftRead(_:))
        draftRetry.faceChanged = { [weak noticeRow] link in
            noticeRow?.actionFill = link.isPressed ? FabricColor.color(.rowPressed) :
                (link.isHovered ? FabricColor.color(.composerText).withAlphaComponent(0.065) : nil)
        }
        trustReview.target = self
        trustReview.action = #selector(reviewTrust(_:))
        trustClose.target = self
        trustClose.action = #selector(closeTrust(_:))
        fieldChrome.install(
            in: self,
            accessories: [
                trustRow, noticeRow, replyRow, toolRule, pollQuestionLabel, textScroll, placeholderField, chipScroll, reviewFiles, plusDisc, plusButton,
                formattingButton, emojiButton, mentionButton, draftsButton, setAsideButton, arrowSendButton, labeledSendButton,
            ],
            acceptsBackgroundHit: { $0 is ComposerFillView || $0 is ComposerNoticeBand },
            clicked: { [weak self] in self?.focusTextAtEnd() })
    }

    /// The strip's two labels.
    private func buildStrip() {
        strip.identifier = NSUserInterfaceItemIdentifier("fabric.part.typing-strip")
        strip.addSubview(typingLine)
        strip.addSubview(returnHint)
        uploadStatus.isHidden = true
        strip.addSubview(uploadStatus)
        addSubview(strip)
    }

    // MARK: Binding

    /// Shows `composer`: its text view goes into the glass and its changes redraw the surface.
    package func bind(_ composer: ComposerController?, subject: ComposerSubject? = nil) {
        ShortcutBindings.shared.observe(self) { [weak self] in self?.refresh() }
        // Revisions belong to one editor. Two fresh drafts can both be at zero
        // while carrying different selections.
        if self.composer !== composer || composer == nil {
            draftRetry.cancelPress()
            endSelectionOffer()
            resumedDraft = false
            installedPoll?.lastAnswer = nil
            self.composer?.clip?.cancelClip()
            showingSubmittedFiles = false
            lastRemoval = nil
            shownAttachments = nil
            if !chips.isEmpty { rebuildChips([]) }
        }
        if let previous = self.composer, previous !== composer {
            if previous.observer === self {
                previous.observer = nil
            }
            if previous.textView.enclosingScrollView === textScroll {
                textScroll.documentView = nil
            }
            previous.attachmentDraftIsSendable = { true }
            previous.textView.focusChanged = { _ in }
            previous.textView.contentChanged = {}
            previous.textView.formatsChanged = {}
            if previous.textView.dropCard === dropCard {
                previous.textView.dropCard = nil
            }
        }
        self.composer = composer
        if let subject { self.subject = subject }
        expandEmptyReply = false
        findOtherDrafts()
        shownDraftCount = nil
        composer?.notEncrypted = self.subject.notEncrypted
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
        composer.attachmentDraftIsSendable = { [weak self] in
            guard let self else { return true }
            let allowed = self.oversizedCount == 0 && !self.chips.contains { $0.attachment.needsFile }
            if !allowed { self.refresh() }
            return allowed
        }
        let view = composer.textView
        view.spelling = formatting.spelling
        view.formatsChanged = { [weak self] in
            self?.refreshPlaceholderVisibility()
            self?.refreshFormatting()
        }
        view.drawsBackground = false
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

    /// Applies the window’s message size to the draft, placeholder and editor measurement in the same turn.
    package func setTextSize(_ pointSize: Double) {
        guard restingTypography.pointSize != pointSize || fieldTypography.pointSize != pointSize else { return }
        restingTypography = ComposerTypography(pointSize: pointSize)
        composer?.textView.setTextSize(pointSize)
        restingDraft?.view.setTextSize(pointSize)
        fittedPlaceholder = nil
        refresh()
    }

    /// Puts `bar` in the composer's place, size and glass, or brings the composer back with `nil`.
    package func showReplacement(_ bar: (any ComposerReplacementBar)?) {
        let leaving = replacement != nil && bar == nil
        if let replacement, replacement !== bar {
            replacement.removeFromSuperview()
        }
        replacement = bar
        if let bar {
            fieldChrome.mountReplacement(bar)
        }
        refresh()
        // The text and its tools are drawn again at once, so the keyboard handed to the composer in the same turn (an
        // accepted invitation's, A74) finds it shown rather than still hidden under the bar that left.
        if leaving {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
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
        layoutStrip(width: bounds.width)
    }

    /// The card's transcript changed: a reply row waiting for its original, or showing one that changed (deleted,
    /// decrypted), reads it again.
    package func replyPreviewMayHaveChanged(event: EventId? = nil) {
        guard let target = replyTarget, event == nil || event == target.event else {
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
        expandEmptyReply = shown && (expandEmptyReply || showsReplyPrompt)
        formatting.shown = shown
        refresh()
    }

    /// The field and the reserved strip beneath it.
    package func accessoryHeight(cardHeight: CGFloat) -> CGFloat {
        self.cardHeight = cardHeight
        let size = measure(width: bounds.width)
        let height = size.glassHeight
        reportedHeight = height
        return height + bottomInset
    }

    /// Keep room for the author and a couple of lines of the message being
    /// answered. The editor can still use the space if its controls require it.
    package func conversationHeight(in height: CGFloat) -> CGFloat {
        let context = 3 * fieldTypography.lineHeight(of: nil) + ComposerLayout.listGap
        return accessoryHeight(cardHeight: max(0, height - context))
    }

    private let pollQuestionLabel = FormKit.label("Poll question", font: FabricFont.font(.prefsLabel), ink: .composerText)

    // MARK: State

    /// A card can display a reply prompt or a saved draft before binding its editor.
    /// Its host activates the right thread when a tool is pressed.
    package var resting: ComposerPurpose? {
        didSet {
            guard resting != oldValue else {
                return
            }
            fittedPlaceholder = nil
            refresh()
        }
    }

    /// Activate the thread's one real editor before acting on a preview.
    package var resumeRestingDraft: (() -> ComposerSurfaceView?)?

    /// Accepts a preview action only after the live editor confirms it loaded the same reply.
    private func resumePreview() -> ComposerSurfaceView? {
        guard let preview = restingDraft?.draft, let loaded = resumeRestingDraft?(),
            loaded.composer?.isShowingReply(preview) == true else { return nil }
        return loaded
    }

    /// Only cards with drafts have a text layout.
    package var restingDraft: ComposerDraftPreview? {
        didSet { updatePreview(from: oldValue) }
    }

    /// Keep inactive replies one line high beside a thread, even when a draft
    /// acquires more lines in the panel. Activating one restores its full editor.
    private var draftExcerpt: String?

    package func showRestingDraft(_ preview: ComposerDraftPreview?, compact: Bool) {
        let excerpt = compact ? preview?.excerpt : nil
        if draftExcerpt != excerpt {
            draftExcerpt = excerpt
            fittedPlaceholder = nil
            needsLayout = true
        }
        restingDraft = compact ? nil : preview
    }

    /// Detach a reused preview from its previous card before mounting it with the current selection of files.
    private func updatePreview(from oldValue: ComposerDraftPreview?) {
        guard restingDraft !== oldValue else { return }
        if let view = restingDraft?.view, let previous = view.enclosingScrollView, previous !== textScroll {
            previous.documentView = nil
        }
        textScroll.documentView = restingDraft?.view
        if restingDraft?.draft.files !== oldValue?.draft.files || restingDraft?.draft.fileNames != oldValue?.draft.fileNames {
            rebuildChips(restingDraft?.draft.attachments ?? [], selection: restingDraft?.draft.files)
        }
        refresh()
    }

    /// Empty replies need a line to start writing. A saved draft keeps its full
    /// editor geometry, and enlarged type keeps the labelled controls below.
    package var restingGlassHeight: CGFloat {
        let chrome = usesLargeText ? ComposerLayout.glassHeightWithoutText(fillRows: [], chipRows: 0) : 2 * ComposerLayout.textTop
        return chrome + fieldTypography.lineHeight(of: nil)
    }

    private var showsReplyPrompt: Bool {
        guard (threadList || resting == .threadReply), !usesLargeText, !expandEmptyReply,
              restingDraft == nil, replacement == nil, composer?.pollDraft == nil, chips.isEmpty else { return false }
        let view = composer?.textView
        return (view?.storage?.length ?? 0) == 0 && view?.trailingParagraph == nil && fillRows.isEmpty
    }

    /// Context and poll rows above the action strip.
    package var fillRows: [ComposerFillRow] {
        guard replacement == nil else {
            return []
        }
        guard let composer else {
            return []
        }
        var rows: [ComposerFillRow] = []
        if trustCopy != nil {
            rows.append(.trust(lines: trustRow.lines(forWidth: max(bounds.width - 2 * sideInset, 1))))
        }
        if composer.notice != nil || composer.needsDraftReview || offeringEarlierMessage || oversizedCount > 0 || chips.contains(where: { $0.attachment.needsFile }) {
            rows.append(.notice(lines: noticeRow.lines(forWidth: max(bounds.width - 2 * sideInset, 1))))
        }
        if replyTarget != nil {
            rows.append(.reply)
        }
        if let poll = composer.pollDraft {
            rows.append(.pollQuestion)
            let fields = poll.choices.count
            let innerWidth = ComposerLayout.textWidth(glassWidth: max(bounds.width - 2 * sideInset, 0))
            let chipRows = ComposerChipContent.rows(of: chips.map(\.content), width: max(innerWidth, 1))
            let collapsed = rows + [.poll(fields: fields, viewport: 0)]
            let fixed = ComposerLayout.glassHeightWithoutText(fillRows: collapsed, chipRows: chipRows) + ComposerLayout.lineHeight
            let availableHeight = max(cardHeight, 0)
            // Show the empty third answer with the first two whenever the form
            // fits in half the conversation. Adding answers must not move the editor.
            let three = min(ComposerPollChoiceList.contentHeight(fields: 3), availableHeight / 2 - fixed)
            let viewport = ComposerPollChoiceList.viewportHeight(
                target: max(availableHeight * ComposerLayout.capShare - fixed, three), available: availableHeight - bottomInset - fixed, fields: fields)
            rows.append(.poll(fields: fields, viewport: viewport))
        }
        return rows
    }

    /// What Send and the Return hint follow.
    package var sendability: ComposerSendability {
        guard let composer, !composer.draftSendCheckPending, composer.needsRecipient == nil,
            !composer.attachments.contains(where: \.needsFile) else {
            return ComposerSendability(text: "", chips: 0, tooLargeChips: 0, editing: false, windowIsKey: keyState == .key)
        }
        let editing: Bool
        if case .edit = composer.model.mode { editing = true } else { editing = false }
        if composer.pollDraft != nil {
            // The poll editor sends once there is a question and two choices (C44): the question stands for the text.
            return ComposerSendability(
                text: composer.pollToStart?.question ?? "", chips: 0, tooLargeChips: oversizedCount, editing: editing, windowIsKey: keyState == .key)
        }
        return ComposerSendability(
            text: composer.textView.string, chips: composer.attachments.count, tooLargeChips: oversizedCount, editing: editing, windowIsKey: keyState == .key)
    }

    /// Reads only the byte counts cached when the chip joined the draft.
    private var oversizedCount: Int {
        guard !showingSubmittedFiles, let limit = attachmentLimit() else { return 0 }
        return chips.count { $0.content.exceeds(limit: limit) }
    }

    /// Marks every refused chip, shows its reason beside the draft and reports whether the draft can upload.
    private func refreshAttachmentLimitNotice(liveNotice: ComposerNotice?) -> Bool {
        let limit = attachmentLimit()
        var refusal: (name: String, warning: ComposerAttachmentSizeWarning)?
        var missing: String?
        for chip in chips where !showingSubmittedFiles {
            if chip.attachment.needsFile {
                let reason: String
                if case .changed = chip.attachment {
                    reason = L10n.composerFileChanged()
                    missing = reason
                } else {
                    reason = L10n.composerFileRecovery()
                    if missing == nil { missing = reason }
                }
                chip.showFailure(ComposerAttachmentSizeWarning(limit: L10n.composerFileReattach(), explanation: reason))
                continue
            }
            guard let limit, chip.content.exceeds(limit: limit) else {
                chip.showFailure(nil)
                continue
            }
            if refusal == nil {
                refusal = (chip.content.name, ComposerAttachmentSizeWarning(
                    // In the server's own units: a limit of 24 MiB is "24 MB" there, not the "25.2 MB" decimal counting gives.
                    limit: ByteCountFormatter.string(fromByteCount: limit, countStyle: .binary),
                    explanation: attachmentLimitReason(limit)))
            }
            chip.showFailure(refusal?.warning)
        }
        let earlier = composer?.earlierMessage != nil && composer?.needsDraftReview != true && missing == nil && refusal == nil && liveNotice == nil && composer?.pollDraft == nil
        offeringEarlierMessage = earlier
        let previousContent = noticeRow.content
        if let missing {
            noticeRow.show(missing, actionTitle: composer?.mayAttach == true ? L10n.composerChooseAgain() : nil)
        } else if let refusal {
            noticeRow.show(refusal.name + ": " + refusal.warning.explanation)
        } else if let liveNotice {
            noticeRow.show(liveNotice.text, actionTitle: liveNotice.offersDraftRetry ? L10n.designTryAgain() : nil)
        } else if composer?.needsDraftReview == true {
            noticeRow.show(L10n.composerCheckDraft(), actionTitle: L10n.composerKeepTogether())
        } else if earlier, let quote = composer?.earlierQuote {
            let empty = composer?.textView.string.isEmpty == true && chips.isEmpty
            let count = composer?.earlierMessage?.count ?? 0
            let resume = count > 1 ? L10n.composerResumeLatest() : L10n.newMessageResumeDraft()
            // Swapping between a file and a reply must not turn the same link
            // into a merge just because the attachment is now in this editor.
            let separate = composer?.earlierHasExtras == true || !chips.isEmpty
            let writing = separate ? L10n.composerSwitchDrafts() : L10n.composerJoinEarlierDraft()
            let content: ComposerNoticeBand.Content = empty ? .resumeDraft : (separate ? .switchDrafts : .draft)
            if previousContent != content {
                noticeRow.sizeDraftActions(resume: resume, key: resumeKey, writing: writing)
            }
            let summary = L10n.composerEarlierDrafts(count: count, quote: quote)
            let excerpt = quote.revealForDisplay()
            let text = count == 1 && !excerpt.isEmpty ? excerpt : summary
            noticeRow.show(text, actionTitle: empty ? resume : writing, content: content, keycap: empty ? resumeKey : nil, spokenText: summary)
        } else if !noticeRow.sentence.stringValue.isEmpty {
            noticeRow.show("")
        }
        if previousContent != noticeRow.content {
            draftRetry.cancelPress()
            // Only what Send includes belongs inside the editor outline.
            // Keep warnings with the field and earlier drafts above it.
            if noticeRow.content == .notice {
                glass.contentView?.addSubview(noticeRow, positioned: .below, relativeTo: replyRow)
            } else if previousContent == .notice {
                addSubview(noticeRow, positioned: .below, relativeTo: fieldChrome.container)
            }
            draftRetry.activatesFocusedReturn = noticeRow.content != .notice
            draftRetry.setAccessibilityHelp(noticeRow.content == .resumeDraft ? L10n.composerResumeHelp() : nil)
        }
        return refusal == nil && missing == nil && composer?.needsDraftReview != true
    }

    /// An immediate Tab can arrive before layout reveals the draft band.
    /// Use the current offer, never the previous frame's visibility.
    func resumeDraftFromKeyboard() {
        guard replacement == nil, !isHiddenOrHasHiddenAncestor,
              offeringEarlierMessage, noticeRow.content == .resumeDraft,
              let composer, composer.textView.string.isEmpty, composer.attachments.isEmpty else { return }
        retryDraftRead(draftRetry)
    }

    /// Act on the recovery notice currently visible in this composer.
    @objc private func retryDraftRead(_ sender: Any?) {
        if chips.contains(where: { $0.attachment.needsFile }) {
            chooseAttachments()
        } else if offeringEarlierMessage, noticeRow.content == .switchDrafts {
            if let menu = draftMenu() {
                _ = MenuCard.show(menu, from: draftRetry, placement: .aboveLeading(0), least: 204)
            }
        } else if offeringEarlierMessage {
            let resuming = noticeRow.content == .resumeDraft
            composer?.joinEarlierMessage()
            resumedDraft = resuming && composer?.earlierMessage == nil
        } else if composer?.notice == nil, composer?.needsDraftReview == true {
            composer?.approveDraft()
        } else {
            composer?.retryDraftRead()
        }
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

    /// What the placeholder says for the composer's state: "Reply…" while it replies to a message or the conversation's
    /// box replies in a thread, and Slack's "Reply to thread…" in the thread card.
    private var purpose: ComposerPurpose {
        guard let composer else {
            return resting ?? .message
        }
        if composer.pollDraft != nil {
            return .pollQuestion
        }
        switch (composer.model.mode, composer.model.timeline) {
        case (.reply, _): return .reply
        case (_, .thread): return .threadReply
        case (.thread, .main): return .reply
        case (.new, .main), (.edit, .main): return .message
        }
    }

    /// The composer changed: redraws everything it shows. The work is what the change needs: chips are rebuilt (and
    /// their files read) only when the attachments changed, the draft is measured once, and the host lays the card out
    /// again only when the glass's height changed.
    private func refresh() {
        measured = nil
        refreshFormattingButton()
        guard let composer else {
            if resting != nil {
                showResting()
            }
            needsLayout = true
            return
        }
        if let target = replyTarget {
            showReply(target)
        }
        if let poll = composer.pollDraft {
            pollRow.show(poll)
        } else {
            installedPoll?.lastAnswer = nil
        }
        if shownAttachments != composer.attachmentsRevision {
            showingSubmittedFiles = !chips.isEmpty && uploads == nil &&
                composer.submittedFilesRevision == composer.attachmentsRevision &&
                (composer.preparingFileCount > 0 || awaitingFile != nil) && (composer.heldSend != nil || composer.textView.string.isEmpty)
            if !showingSubmittedFiles {
                shownAttachments = composer.attachmentsRevision
                rebuildChips(composer.attachments, selection: composer.selectedFiles)
            }
        }
        let canUpload = refreshAttachmentLimitNotice(liveNotice: composer.notice) && composer.needsRecipient == nil
        plusButton.showActivity(
            composer.isReadingLocation ? L10n.composerLocationReading() : nil,
            animates: composer.isReadingLocation && composer.presentation == .onScreen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if sendButton.isEnabled != canUpload {
            let window = composer.window
            let shouldMoveFocus = !canUpload && window?.firstResponder === sendButton
            sendButton.isEnabled = canUpload
            if shouldMoveFocus {
                window?.selectKeyView(following: sendButton)
            }
        }
        updateDraftCount()
        sendButton.isTinted = !composer.needsDraftReview && sendability.sends
        if !composer.textView.isHiddenOrHasHiddenAncestor {
            textFocused = composer.window?.firstResponder === composer.textView
        }
        refreshFormatting()
        refreshHint()
        needsLayout = true
        let size = measure(width: bounds.width)
        let height = size.glassHeight
        if height != reportedHeight {
            statistics.hostLayouts &+= 1
            heightChanged()
            composer.textView.viewportHeightChanged()
        }
    }

    /// The arrow exits a block only at the document end. Check the current
    /// paragraph there without walking every line in a long draft.
    private static func exitHint(for composer: ComposerController) -> ReturnHint.Block? {
        let view = composer.textView
        let selection = view.selectedRange()
        guard selection.length == 0, selection.location == view.storage?.length,
            !view.hasMarkedText(), composer.popupVisibility == .hidden else { return nil }
        switch view.paragraphBlock(at: selection.location) {
        case .codeBlock(_): return view.caretLine() == .insideCodeBlock(.code) ? .code : nil
        case .quote: return .quote
        default: return nil
        }
    }

    private func refreshHint() {
        guard let composer else { return }
        let setting = composer.textView.returnSetting
        let reason = !subject.notEncrypted && composer.pollDraft == nil && SlashCommandParser.carriesModerationReason(composer.textView.string)
            && composer.textView.paragraphBlock(at: 0) == nil && !composer.textView.isInCode(at: 0)
        // Use the reserved hint line for local work. A temporary progress band here
        // would move the transcript twice in the first frames of a send.
        let preparing = reason ? 0 : composer.preparingFileCount
        let block = reason || preparing > 0 ? nil : Self.exitHint(for: composer)
        if shownHint?.block != block || shownHint?.setting != setting || shownHint?.reason != reason || shownHint?.preparing != preparing {
            let hint = ReturnHint(
                setting: setting,
                plain: ComposerShortcuts.keyName(for: ComposerShortcuts.send),
                shifted: ComposerShortcuts.keyName(for: ComposerShortcuts.newLine), block: block)
            let text: NSAttributedString
            if preparing > 0 {
                let label = L10n.composerPreparingFiles(count: preparing)
                text = ComposerAccessoryText.plain(label, font: FabricFont.font(.returnHint), ink: FabricColor.color(.headerSecondary))
            } else {
                text = reason ? Self.reasonText() : Self.hintText(hint)
            }
            returnHint.attributedStringValue = text
            sendButton.slackTooltip = SlackTooltip(L10n.tooltipSendNow(), keys: hint.sendKey.isEmpty ? [] : [hint.sendKey], placement: .above)
            composer.textView.setAccessibilityHelp(reason ? L10n.moderationReasonNotEncrypted() : hint.text)
            shownHint = (setting, reason, preparing, block, stripWidth(of: text))
            needsLayout = true
        }
    }

    /// A strip label's width: its text's width rounded up, plus 4 pt.
    private func stripWidth(of text: NSAttributedString) -> CGFloat {
        text.size().width.rounded(.up) + 4
    }

    /// How the editor gained its current focus.
    private var fieldFocus: ComposerFieldFocus {
        if keyboardFocused && textFocused && replacement == nil {
            return .keyboard
        }
        return textFocused ? .editing : .resting
    }

    /// Updates the inside outline before the next layout positions its outside halo.
    private func refreshFieldFocus() {
        edge.focus = fieldFocus
        // Keep the excerpt still when the keyboard moves to a thread.
        if noticeRow.content == .resumeDraft { resumeKey.alphaValue = textFocused ? 1 : 0 }
        sendButton.isPrimary = resting == nil && (textFocused || composer?.window == nil || composer?.pollDraft != nil)
    }

    /// The formatting bar's pressed cells for the selection, greyed while the text field lacks the focus, and the box's
    /// edge, darker while the field has the focus.
    private func refreshFormatting() {
        refreshFieldFocus()
        guard let composer else { return }
        let view = composer.textView
        // Applying a style replaces the selection and restores it as one edit.
        // Leave the row live until the editor reports the finished selection.
        guard case .textSystem = view.editSource else { return }
        let before = formattingShown
        let selected = view.selectedRange()
        if selected.length == 0 || selected.length == view.storage?.length || view.hasMarkedText() || formatting.shown {
            endSelectionOffer()
        } else if textFocused, !compactFormatting, !usesLargeText, selectionTools == .none, selectionReveal == nil {
            // A rapid select-and-replace should not flash the whole toolbar.
            let clock = OpenedClock.continuous(of: composer.time)
            let deadline = clock.now.advanced(by: .milliseconds(150))
            selectionReveal = composer.tasks.spawnCancellable(tracked: composer.time.activity, "composer.selection") { [weak self] in
                do { try await clock.sleep(until: deadline) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.selectionReveal = nil
                guard self.textFocused, self.selectionTools == .none, !self.formatting.shown else { return }
                self.selectionTools = .offered
                self.refreshFormatting()
                self.refreshFormattingButton()
                self.needsLayout = true
            }
        }
        if before != formattingShown {
            refreshFormattingButton()
            needsLayout = true
        }
        guard formattingShown else { return }
        formattingRow.show(active: view.formatsCoveringSelection(), focused: textFocused, paragraph: view.paragraphStyleCoveringSelection())
    }

    private func endSelectionOffer() {
        selectionReveal?.cancel()
        selectionReveal = nil
        selectionTools = .none
    }

    /// The same action and hint apply before and after a thread takes the keyboard.
    private func refreshFormattingButton() {
        let toggle = formattingShown ? L10n.tooltipHideFormatting() : L10n.tooltipShowFormatting()
        let title = usesLargeText || compactFormatting ? L10n.composerFormatting() : toggle
        let position: NSControl.ImagePosition = usesLargeText ? .noImage : .imageOnly
        guard formattingHint != title || formattingButton.imagePosition != position else { return }
        formattingHint = title
        formattingButton.imagePosition = position
        formattingButton.attributedTitle = usesLargeText ? Self.formattingTitle : NSAttributedString()
        formattingButton.slackTooltip = SlackTooltip(title, delay: ComposerToolMotion.tooltipDelay)
        formattingButton.setVoiceOverLabel(title)
    }

    /// A draft still has a Send action in its resting box. Use the preview only to
    /// paint the button. Return always belongs to the actual first responder.
    private func showResting() {
        refreshFieldFocus()
        updateDraftCount()
        installedFormatting?.isHidden = true
        let canSend = restingDraft.map {
            ComposerSendability(
                text: $0.view.string, chips: chips.count, tooLargeChips: oversizedCount,
                editing: false, windowIsKey: keyState == .key).sends
        } ?? false
        sendButton.isTinted = canSend && restingDraft?.draft.poll == nil && resumeRestingDraft != nil && !chips.contains { $0.attachment.needsFile }
        sendButton.slackTooltip = sendButton.isTinted ? SlackTooltip(L10n.tooltipSendNow(), placement: .above) : nil
    }

    /// Commands start a message, so the action is available while the editor is empty.
    private var canInsertCommand: Bool { composer?.textView.string.isEmpty == true }

    /// The placeholder hides under text, including marked text, or a block on the empty first paragraph.
    private func refreshPlaceholderVisibility() {
        let view = composer?.textView ?? restingDraft?.view
        placeholderField.show(isEmpty: view?.string.isEmpty != false, startsWithBlock: view?.paragraphBlock(at: 0) != nil, isReplaced: replacement != nil)
    }

    /// Rebuilds the chips for the attachments, which changed: a chip already shown for the same attachment is kept with
    /// its thumbnail; a new chip reads its file's size once and its thumbnail off the main actor.
    private func rebuildChips(_ attachments: [ComposerAttachment], selection: DraftFiles? = nil) {
        var kept: [ComposerAttachment: [ComposerChipView]] = [:]
        for chip in chips.reversed() {
            kept[chip.attachment, default: []].append(chip)
        }
        chips = attachments.enumerated().map { index, attachment in
            let chip: ComposerChipView
            if let reused = kept[attachment]?.popLast() {
                chip = reused
            } else {
                statistics.chipReads &+= 1
                let revision = selection == nil || suppliedSize != nil ? nil : ComposerChipPreviews.revision(of: attachment)
                let content = ComposerChipContent(attachment: attachment, size: { revision?.byteCount ?? fileSize($0) })
                let preview = chipPreviews.cached(at: index, in: selection, revision: revision)
                let image = preview.map { NSImage(cgImage: $0.image, size: .zero) }
                chip = ComposerChipView(content: content, attachment: attachment, image: image)
                chipDocument.append(chip)
                if let preview {
                    chip.showLength(preview.seconds)
                } else if content.isVisual {
                    let read = thumbnail
                    let length = videoLength
                    thumbnailTasks.spawn { [weak chip, chipPreviews] in
                        guard chip != nil else { return }
                        let (image, seconds) = await chipPreviews.load(
                            attachment, at: index, in: selection, revision: revision, video: content.isVideo, thumbnail: read, length: length)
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
        nameSimilarFiles()
        for group in kept.values {
            for chip in group { chip.removeFromSuperview() }
        }
    }

    /// Adjacent sorted names have the longest common prefixes. When AppKit's middle
    /// truncation would hide the difference, lead with the part the sender needs to check.
    private func nameSimilarFiles() {
        let local = chips.compactMap { chip -> (chip: ComposerChipView, folder: URL)? in
            guard case .selected(let file) = chip.attachment else { return nil }
            return (chip, file.url.deletingLastPathComponent())
        }
        for group in Dictionary(grouping: local, by: { $0.chip.content.name }).values where group.count > 1 {
            let folders = Set(group.map(\.folder))
            guard folders.count > 1 else { continue }
            // Two exports can both be in directories called “Final”. Use only
            // as many trailing components as it takes to tell the sources apart.
            let paths = folders.map { $0.pathComponents.dropFirst() }
            var depth = 1
            while paths.contains(where: { $0.count > depth }), Set(paths.map { $0.suffix(depth) }).count < paths.count {
                depth += 1
            }
            for (chip, folder) in group {
                let hint = folder.pathComponents.dropFirst().suffix(depth).joined(separator: " / ")
                chip.distinguish(in: hint.isEmpty ? "/" : DisplayNames.visible(hint))
            }
        }
        let files = chips.filter { !$0.content.isVisual }.sorted { $0.content.name < $1.content.name }
        for (index, chip) in files.enumerated() {
            let name = chip.content.name
            let prefix = [index - 1, index + 1].filter { files.indices.contains($0) }.map {
                name.commonPrefix(with: files[$0].content.name).count
            }.max() ?? 0
            guard prefix >= 8, prefix < name.count else {
                chip.distinguishingName = nil
                continue
            }
            chip.distinguishingName = "…" + name.dropFirst(prefix)
        }
    }

    @objc private func showFileList(_ sender: NSButton) {
        let menu = NSMenu()
        for chip in chips {
            let item = NSMenuItem(title: chip.localTitle, action: #selector(revealFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = chip
            menu.addItem(item)
        }
        _ = MenuCard.show(menu, from: sender, placement: .aboveLeading(0), least: min(420, bounds.width))
    }

    @objc private func revealFile(_ sender: NSMenuItem) {
        guard !showingSubmittedFiles, let chip = sender.representedObject as? ComposerChipView, chips.contains(where: { $0 === chip }) else { return }
        if composer?.window?.firstResponder === chip.remove {
            chipScroll.reveal(chip)
        } else {
            composer?.window?.makeFirstResponder(chip.remove)
        }
    }

    /// The new-line hint as Slack writes it, "**Shift + Return** to add a new line": the whole line in the role's one grey,
    /// the key name bold.
    package static func hintText(_ hint: ReturnHint) -> NSAttributedString {
        let font = FabricFont.font(.returnHint)
        let bold = FabricFont.font(size: font.pointSize, weight: .bold, design: .standard)
        return ComposerAccessoryText.hint(hint.text, font: font, ink: FabricColor.color(.composerGlyph), emphasis: bold, ranges: hint.keyRanges)
    }

    /// The line that takes the Return hint's place while a `/kick`, `/ban` or `/unban` with a reason is typed in an
    /// encrypted conversation: "The reason is not encrypted.", in the hint's font and grey.
    package static func reasonText() -> NSAttributedString {
        ComposerAccessoryText.plain(L10n.moderationReasonNotEncrypted(), font: FabricFont.font(.returnHint), ink: FabricColor.color(.composerGlyph))
    }

    // MARK: Layout

    /// The box's height and layout at `width` for the composer's state, measured once per change of the state or the
    /// text and kept for the layout that follows. The draft is read in place, never copied, and laid out at most once.
    private func measure(width: CGFloat) -> ComposerMeasure {
        let windowHeight = unsafe window?.contentView?.bounds.height
        if let measured, measured.width == width, measured.cardHeight == cardHeight, measured.windowHeight == windowHeight {
            return measured.value
        }
        let value = freshMeasure(width: width, windowHeight: windowHeight)
        measured = (width, cardHeight, windowHeight, value)
        return value
    }

    /// `measure(width:)` without the kept value.
    private func freshMeasure(width: CGFloat, windowHeight: CGFloat?) -> ComposerMeasure {
        let glassWidth = max(width - 2 * sideInset, 0)
        if let replacement {
            return ComposerMeasure(glassHeight: replacement.barHeight(forWidth: glassWidth), textHeight: ComposerLayout.lineHeight, documentHeight: ComposerLayout.lineHeight)
        }
        let textWidth = ComposerLayout.textWidth(glassWidth: glassWidth)
        if let restingDraft {
            return restingDraft.measure(glassWidth: glassWidth, cardHeight: cardHeight, windowHeight: windowHeight)
        }
        if showsReplyPrompt {
            let line = fieldTypography.lineHeight(of: nil)
            return ComposerMeasure(glassHeight: restingGlassHeight, textHeight: line, documentHeight: line)
        }
        let chipRows = ComposerChipContent.rows(of: chips.map(\.content), width: max(textWidth, 1))
        let fills = fillRows
        let lineHeight = fieldTypography.lineHeight(of: nil)
        let available = max(cardHeight, 0)
        let space = ComposerLayout.EditorSpace(
            fillRows: fills, chipRows: chipRows, cardHeight: available, windowHeight: windowHeight, line: lineHeight, inset: bottomInset)
        guard let view = composer?.textView, let text = view.storage, text.length > 0 || view.trailingParagraph != nil, textWidth > 0 else {
            return ComposerMeasure(glassHeight: space.fixed + lineHeight, textHeight: lineHeight, documentHeight: lineHeight, files: space.files)
        }
        statistics.textMeasures &+= 1
        return Self.measureText(view, textWidth: textWidth, space: space, cardHeight: available, trackShown: &trackShown)
    }

    /// Measures both resting and active editors with the same wrapping, chip space and scroll threshold.
    fileprivate static func measureText(
        _ view: ComposerTextView, textWidth: CGFloat, space: ComposerLayout.EditorSpace, cardHeight: CGFloat, trackShown: inout Bool
    ) -> ComposerMeasure {
        let lineHeight = view.typography.lineHeight(of: nil)
        let (bottoms, tracked) = ComposerTextTrack.fit(width: textWidth + 2 * ComposerNativeEditor.caretInset, room: space.limit, shown: &trackShown) {
            view.lineBottoms(width: $0)
        }
        let height = ComposerLayout.glassHeight(lineBottoms: bottoms, space: space, cardHeight: cardHeight, bodyLineHeight: lineHeight)
        let textHeight = max(height.glass - space.fixed, lineHeight)
        return ComposerMeasure(
            glassHeight: space.fixed + textHeight, textHeight: textHeight, documentHeight: max(textHeight, TextScaling.roundedUpToHalf(bottoms.last ?? 0)),
            files: space.files, tracked: tracked)
    }

    /// Places the glass, its content and the strip.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let measured = measure(width: width)
        let glassWidth = max(width - 2 * sideInset, 0)
        let fills = fillRows
        // A resting or reused composer can still have the previous editor's
        // notice view. Reserve only space included in this measurement.
        let previewHeight = noticeRow.content == .notice ? 0 : fills.first { Self.sameKind($0, .notice(lines: 1)) }?.height ?? 0
        let glassHeight = measured.glassHeight - previewHeight
        let glassFrame = CGRect(x: sideInset, y: bounds.height - bottomInset - glassHeight, width: glassWidth, height: glassHeight)
        if previewHeight > 0 {
            noticeRow.frame = CGRect(x: sideInset, y: glassFrame.minY - previewHeight, width: glassWidth,
                                     height: previewHeight - ComposerFieldMetrics.halo)
        }
        fieldChrome.place(in: glassFrame, focus: fieldFocus)
        strip.frame = CGRect(
            x: 0, y: bounds.height - ComposerLayout.stripBottom - ComposerLayout.stripHeight, width: width, height: ComposerLayout.stripHeight)
        let tools: [NSView] = [
            textScroll, plusDisc, plusButton, formattingButton, emojiButton, mentionButton, draftsButton,
            arrowSendButton, labeledSendButton,
        ]
        if let replacement {
            installedFormatting?.isHidden = true
            setAsideButton.isHidden = true
            (tools + [trustRow, noticeRow, replyRow, toolRule, placeholderField, chipScroll, reviewFiles]).forEach { $0.isHidden = true }
            installedPoll?.isHidden = true
            replacement.isHidden = false
            replacement.frame = CGRect(origin: .zero, size: glassFrame.size)
            strip.isHidden = true
            return
        }
        strip.isHidden = false
        tools.forEach { $0.isHidden = false }
        arrowSendButton.isHidden = usesLargeText
        labeledSendButton.isHidden = !usesLargeText
        layoutTools(glassWidth: glassWidth, glassHeight: glassHeight)
        if composer?.pollDraft != nil {
            // A poll is also a draft. Keep the way back to other unfinished messages.
            installedFormatting?.isHidden = true
            [plusDisc, plusButton, formattingButton, emojiButton, mentionButton, toolRule].forEach { $0.isHidden = true }
            draftsButton.isHidden = composer?.earlierMessage == nil || plusButton.frame.isEmpty
            if !draftsButton.isHidden { draftsButton.frame = plusButton.frame }
        }
        layoutText(measured, glassWidth: glassWidth, fills: fills, previewHeight: previewHeight)
        layoutStrip(width: width)
    }

    /// Keep Aa in reach for closing, with the formatting tools beside it in either writing direction.
    private func layoutTools(glassWidth: CGFloat, glassHeight: CGFloat) {
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        if showsReplyPrompt {
            setAsideButton.isHidden = true
            if compactFormatting {
                compactFormatting = false
                refreshFormattingButton()
            }
            arrowSendButton.isHidden = true
            toolRule.isHidden = true
            installedFormatting?.isHidden = true
            formattingButton.isUnderlined = false
            draftsButton.isHidden = !draftsButton.isEnabled || glassWidth < 262
            let side = ComposerLayout.cell
            var x = glassWidth - ComposerToolbarMetrics.leading
            for button in [formattingButton, mentionButton, emojiButton, plusButton, draftsButton] where !button.isHidden {
                x -= side
                button.frame = CGRect(x: rtl ? glassWidth - x - side : x, y: (glassHeight - side) / 2, width: side, height: side)
                x -= ComposerLayout.cellGap
            }
            plusDisc.frame = plusButton.frame
            return
        }
        let space = glassWidth - sendButton.intrinsicContentSize.width
        draftsButton.isHidden = space < 186
        mentionButton.isHidden = space < 218
        let tools = [plusButton, emojiButton, mentionButton, draftsButton].filter { !$0.isHidden }
        ComposerActionStrip.placeTools(
            in: CGRect(x: 0, y: 0, width: glassWidth, height: glassHeight),
            leadingTools: tools, addDisc: plusDisc,
            more: formattingButton, send: sendButton, direction: userInterfaceLayoutDirection,
            sendWidth: sendButton.intrinsicContentSize.width)
        let mark = formattingButton.frame
        let start = (rtl ? glassWidth - mark.maxX : mark.minX) + 7
        let end = rtl ? glassWidth - sendButton.frame.maxX : sendButton.frame.minX
        let rowStart = start + mark.width + 4
        let available = end - rowStart - 4
        if compactFormatting != (available < ComposerLayout.cell) {
            compactFormatting = available < ComposerLayout.cell
            refreshFormattingButton()
        }
        let inline = formattingShown && !compactFormatting
        let style = ComposerFormattingRow.Style.inline
        let count = style.formats.count
        let rules = style.groupStarts.count
        let full = CGFloat(count) * style.cell.width + ComposerLayout.paragraphCell
            + CGFloat(count - rules) * style.gap + CGFloat(rules) * (2 * style.ruleGap + ComposerLayout.rule.width)
        let width = min(full, max(0, available))
        func rect(_ offset: CGFloat, _ width: CGFloat) -> CGRect {
            CGRect(x: rtl ? glassWidth - offset - width : offset, y: mark.minY, width: width, height: mark.height)
        }
        toolRule.isHidden = false
        toolRule.frame = rect(start - 7, 1).insetBy(dx: 0, dy: 4)
        let size = usesLargeText ? ceil(Self.formattingTitle.size().width) + 16 : mark.width
        formattingButton.frame = rect(start, min(size, max(0, end - start)))
        formattingButton.isUnderlined = inline
        if let row = inline ? formattingRow : installedFormatting {
            row.frame = rect(rowStart, width)
            row.isHidden = !inline
        }
        // Keep this with the editing tools and away from Send. When the strip
        // is full, the same action remains available through the pencil.
        let leading = (inline ? rowStart + width : start + size) + 12
        let title = resumedDraft ? ceil(setAsideButton.intrinsicContentSize.width) : 0
        let offer = resumedDraft && composer?.canSetDraftAside == true && composer?.pollDraft == nil && leading + title + 20 <= end
        setAsideButton.isHidden = !offer
        if offer { setAsideButton.frame = rect(leading, title) }
    }

    private static var formattingTitle: NSAttributedString {
        NSAttributedString(string: L10n.composerFormatting(), attributes: [
            .font: FabricFont.font(.headerTab), .foregroundColor: FabricColor.color(.composerGlyph),
        ])
    }

    /// The bands, the text area, the placeholder and the chip band.
    private func layoutText(_ measured: ComposerMeasure, glassWidth: CGFloat, fills: [ComposerFillRow], previewHeight: CGFloat) {
        let choices = fills.first { Self.sameKind($0, .poll(fields: 0)) }
        let leadingFills = fills.filter { !Self.sameKind($0, .poll(fields: 0)) }
        var y: CGFloat = 0
        for (row, view) in [
            (ComposerFillRow.trust(lines: 2), trustRow as NSView), (.notice(lines: 1), noticeRow), (.reply, replyRow),
            (.pollQuestion, pollQuestionLabel),
        ] {
            guard let present = fills.first(where: { Self.sameKind($0, row) }) else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            if view === noticeRow, previewHeight > 0 { continue }
            let inset = row == .pollQuestion ? ComposerLayout.textInset : 0
            let top: CGFloat = row == .pollQuestion ? 6 : 0
            view.frame = CGRect(x: inset, y: y + top, width: max(0, glassWidth - 2 * inset), height: present.height - top)
            y += present.height
        }
        let track = measured.tracked ? ComposerTextTrack.width : 0
        var textFrame = CGRect(
            x: ComposerLayout.textInset, y: ComposerLayout.textTop(under: leadingFills) - previewHeight,
            width: max(ComposerLayout.textWidth(glassWidth: glassWidth) - track, 0),
            height: measured.textHeight)
        if showsReplyPrompt {
            let margin = min(textFrame.width, (draftsButton.isHidden ? 4 : 5) * (ComposerLayout.cell + ComposerLayout.cellGap))
            textFrame.size.width -= margin
            if userInterfaceLayoutDirection == .rightToLeft { textFrame.origin.x += margin }
        }
        textTrack.place(measured.tracked ? CGRect(
            x: glassWidth - ComposerLayout.edgeWidth - ComposerTextTrack.width, y: textFrame.minY - ComposerTextTrack.padding,
            width: ComposerTextTrack.width, height: textFrame.height + 2 * ComposerTextTrack.padding) : nil)
        if let editor = composer?.textView ?? restingDraft?.view {
            editor.placeViewport(in: textScroll, textFrame: textFrame, documentHeight: measured.documentHeight)
        } else {
            textScroll.frame = ComposerNativeEditor.viewport(for: textFrame)
        }
        if let choices {
            pollRow.isHidden = false
            pollRow.frame = CGRect(x: 0, y: textFrame.maxY, width: glassWidth, height: choices.height)
        } else {
            installedPoll?.isHidden = true
        }
        layoutPlaceholder(in: textFrame)
        let reviewHeight = measured.files.review
        let field = textFrame.offsetBy(dx: 0, dy: choices?.height ?? 0)
        reviewFiles.isHidden = reviewHeight == 0
        if reviewHeight > 0 {
            let title = L10n.composerReviewFiles(count: chips.count)
            if reviewFiles.title != title { reviewFiles.title = title }
            let width = min(field.width, reviewFiles.intrinsicContentSize.width + 2)
            let x = userInterfaceLayoutDirection == .rightToLeft ? field.maxX - width : field.minX
            reviewFiles.frame = CGRect(x: x, y: field.maxY + 5, width: width, height: reviewHeight)
        }
        let previousBand = chipScroll.frame.size
        chipScroll.place(
            chipViews: chips, sizes: chips.map { $0.content.size },
            under: field.offsetBy(dx: 0, dy: reviewHeight),
            height: measured.files.gallery, direction: userInterfaceLayoutDirection)
        // Wrapping moves the focused file to a different row. Keep its full name
        // and action visible without undoing a deliberate scroll on the next layout.
        if previousBand != chipScroll.frame.size, let focused = composer?.window?.firstResponder as? NSButton,
           let chip = chips.first(where: { $0.remove === focused }) {
            chipScroll.reveal(chip)
        }
        if let removal = lastRemoval {
            lastRemoval = nil
            if chips.indices.contains(removal.index) {
                chips[removal.index].followRemoval(at: removal.location)
            }
        }
    }

    /// Whether two fill rows are the same row.
    private static func sameKind(_ lhs: ComposerFillRow, _ rhs: ComposerFillRow) -> Bool {
        switch (lhs, rhs) {
        case (.trust, .trust), (.notice, .notice), (.reply, .reply), (.poll, .poll), (.formatting, .formatting), (.pollQuestion, .pollQuestion): true
        default: false
        }
    }

    /// The placeholder over the empty text area's first line, cut to its width.
    /// It is fitted again only when the conversation, the purpose or the width changed, never on a keystroke.
    private func layoutPlaceholder(in textFrame: CGRect) {
        refreshPlaceholderVisibility()
        let purpose = purpose
        let typography = fieldTypography
        if let fitted = fittedPlaceholder, fitted.subject == subject, fitted.purpose == purpose, fitted.width == textFrame.width {
            placeholder = fitted.value
        } else {
            let full: ComposerPlaceholder
            if let draftExcerpt {
                full = ComposerPlaceholder(lead: L10n.searchConversationDraft() + " ·", glyph: nil, name: draftExcerpt, suffix: nil)
            } else if composer?.needsRecipient == nil {
                full = ComposerPlaceholder(subject: subject, purpose: purpose)
            } else {
                full = ComposerPlaceholder(lead: L10n.newMessagePaneTitle(), glyph: nil, name: nil, suffix: nil)
            }
            let ink: ColourRole = draftExcerpt == nil ? .composerPlaceholder : .composerText
            var visual = full
            if protectionInHeader { visual.suffix = nil }
            placeholder = visual.fitted(to: textFrame.width) { Self.placeholderText($0, ink: ink, typography: typography).size().width }
            fittedPlaceholder = (subject, purpose, textFrame.width, placeholder)
            placeholderField.attributedStringValue = Self.visiblePlaceholder(placeholder, ink: ink, typography: typography, width: textFrame.width)
            composer?.textView.setAccessibilityPlaceholderValue(full.spoken)
            composer?.textView.setAccessibilityLabel(full.spoken)
        }
        // A label draws its text 2 pt inside its frame; the frame starts 2 pt early so the placeholder stands where typed
        // text starts.
        placeholderField.place(over: textFrame, lineHeight: typography.lineHeight(of: nil))
    }

    /// At large text sizes the safety cue can take the whole line. Keep the cue legible even in the thread card.
    private static func visiblePlaceholder(
        _ placeholder: ComposerPlaceholder, ink: ColourRole, typography: ComposerTypography, width: CGFloat
    ) -> NSAttributedString {
        let text = placeholderText(placeholder, ink: ink, typography: typography)
        guard placeholder.suffix != nil, text.size().width > width else { return text }
        let warning = ComposerPlaceholder(lead: L10n.headerNotEncrypted(), glyph: nil, name: nil, suffix: nil)
        let warningWidth = placeholderText(warning, ink: ink, typography: typography).size().width
        let pointSize = typography.pointSize * min(1, max(width - 1, 1) / max(warningWidth, 1))
        return placeholderText(warning, ink: ink, typography: ComposerTypography(pointSize: pointSize))
    }

    /// The placeholder drawn as Slack writes it, in `composerPlaceholder` at the text's 15 pt: "Message #design-review"
    /// with the "#" against the name for a room anyone can join; for a room people must be invited to or ask to join, the
    /// sidebar's lock glyph against the name instead; "Message Ava Chen" for a person.
    package static func placeholderText(
        _ placeholder: ComposerPlaceholder, ink: ColourRole = .composerPlaceholder, typography: ComposerTypography = .standard
    ) -> NSAttributedString {
        let font = typography.font(for: .plain, in: nil)
        let mark: ComposerAccessoryText.RoomMark = switch placeholder.glyph {
        case .number: .number
        case .privateRoom: .icon(FabricSymbol.image(SymbolUse(.lock, ComposerAccessoryText.lockSize)))
        case .none: .none
        }
        let lineHeight = typography.lineHeight(of: nil)
        return ComposerAccessoryText.placeholder(
            lead: placeholder.lead, name: placeholder.name, suffix: placeholder.suffix, mark: mark, font: font,
            ink: FabricColor.color(ink), baseline: ComposerTypography.centring(font, inLine: lineHeight), lineHeight: lineHeight)
    }

    /// The typing line from the box's leading edge; the new-line hint, shown while there is text Return would send and
    /// hidden when it would come within 16 pt of the typing line, placed as Slack places it: its ink ends 1.5 pt inside
    /// Send's trailing edge and sits on a baseline 16.5 pt under the box (`composer/022`, `composer/034`).
    private func layoutStrip(width: CGFloat) {
        let inner = max(width - 2 * sideInset, 0)
        let hintWidth = shownHint?.width ?? 0
        let font = FabricFont.font(.returnHint)
        let hintFrame = ComposerLayout.hintFrame(
            width: hintWidth, glassWidth: inner, ascender: font.ascender, lineHeight: font.ascender - font.descender, inset: sideInset, bottomInset: bottomInset)
        // The reason's line says what the server can read, so it never gives way to the typing line, which is cut instead.
        let reason = shownHint?.reason == true
        let preparing = (shownHint?.preparing ?? 0) > 0
        let trailing = width - sideInset
        let end = reason ? max(sideInset, hintFrame.minX - 16) : trailing
        let room = max(0, end - sideInset)
        // Leave the start of a typing notice visible alongside the upload. A
        // moderation warning always keeps its entire width.
        let statusWidth = uploads == nil || preparing ? 0 : uploadStatus.width(limit: room - min(typingWidth, room / 3))
        uploadStatus.isHidden = statusWidth == 0
        uploadStatus.frame = CGRect(x: end - statusWidth, y: 0, width: statusWidth, height: ComposerLayout.stripHeight)
        let typingLimit = statusWidth > 0 ? max(0, room - statusWidth - 16)
            : (reason || preparing ? max(0, hintFrame.minX - sideInset - 16) : inner)
        let typingWidth = min(typingWidth, typingLimit)
        typingLine.frame = CGRect(x: sideInset, y: 0, width: typingWidth, height: ComposerLayout.stripHeight)
        let sendability = sendability
        let keyHintFits = (textFocused || composer?.window == nil) && (typingWidth == 0 || typingWidth + 16 + hintWidth <= inner)
        let showsHint = preparing || (sendability.sends && sendability.hasText && (reason || keyHintFits))
        returnHint.isHidden = !showsHint || (statusWidth > 0 && !reason)
        returnHint.frame = hintFrame
        let mirror = LayoutMirror(width: width, direction: userInterfaceLayoutDirection)
        returnHint.alignment = mirror.rightToLeft ? .left : .right
        mirror.apply(to: [typingLine, returnHint, uploadStatus])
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
            return installedFormatting?.canOpenMore == true ? { [weak self] in self?.formattingRow.openMore(nil) } : nil
        case .moreTools:
            return { [weak self] in self?.openMoreTools(nil) }
        case .emoji: return { [weak self] in self?.openEmoji(nil) }
        case .mention: return { [weak self] in self?.insertMention(nil) }
        case .slashCommands:
            return canInsertCommand ? { [weak self] in self?.insertCommand(nil) } : nil
        case .add: return { [weak self] in self?.openAddMenu(nil) }
        case .photos: return canChooseAttachments ? { [weak self] in self?.chooseAttachments(visual: true) } : nil
        case .stickers:
            return offersStickers ? { [weak self] in self?.stickersChosen(nil) } : nil
        case .location:
            return offersLocation && !composer.isReadingLocation ? { [weak self] in self?.locationChosen(nil) } : nil
        case .poll:
            return offersPoll ? { [weak self] in self?.pollChosen(nil) } : nil
        case .removeAttachment:
            guard let focused = composer.window?.firstResponder as? NSButton, chips.contains(where: { $0.remove === focused }) else { return nil }
            return { [weak self, weak focused] in
                if let focused { self?.removeChip(focused) }
            }
        case .reviewDevices:
            guard trustCopy?.offersReview == true, reviewDevices != nil else { return nil }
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
            return { [weak self] in self?.pollRow.choiceRemoved?(focusedTag) }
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

    @objc private func recordClip(_ sender: NSMenuItem) {
        guard let composer, composer.clip == nil, let parent = FormKit.window(of: self) else { return }
        guard canChooseAttachments else { composer.refuseAttachment(); return }
        let recorder = ComposerClip(video: sender.tag == 1) { [weak self, weak composer] url in
            composer?.clip = nil
            guard let url else { return }
            guard let self, let composer, self.composer === composer, self.canChooseAttachments else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            composer.attach([.file(url)])
        }
        composer.clip = recorder
        Task { await recorder.show(in: parent) }
    }

    /// A click, a secondary click and the keyboard open the same set of choices. Picking files
    /// stages them for review. List and code styles live with the other formatting tools.
    package func addMenu() -> NSMenu {
        let menu = NSMenu()
        appendWritingTools(to: menu, includeMention: mentionButton.isHidden)
        menu.addItem(.separator())
        let sectionStart = menu.numberOfItems
        if offersStickers {
            menu.addItem(addItem(L10n.composerAddStickers(), .heartSquare, #selector(stickersChosen(_:))))
        }
        if offersLocation, let composer {
            let item = addItem(L10n.composerAddLocation(), .location, #selector(locationChosen(_:)))
            if composer.isReadingLocation {
                item.title = L10n.composerLocationReading()
                item.action = nil
                item.isEnabled = false
            }
            menu.addItem(item)
        }
        if offersPoll {
            let item = NSMenuItem(title: L10n.composerAddPoll(), action: #selector(pollChosen(_:)), keyEquivalent: "")
            item.target = self
            item.image = FabricSymbol.image(SymbolUse(.chartBarXaxis, 15))
            menu.addItem(item)
        }
        if menu.numberOfItems > sectionStart { menu.addItem(.separator()) }
        let video = addItem(L10n.composerRecordVideo(), .video, #selector(recordClip(_:)), tag: 1)
        video.image = ComposerToolMotion.clipIcon(video: true)
        menu.addItem(video)
        let audio = addItem(L10n.composerRecordAudio(), .micFill, #selector(recordClip(_:)))
        audio.image = ComposerToolMotion.clipIcon(video: false)
        menu.addItem(audio)
        // The menu opens upwards. Keep the two file choices nearest the + even when
        // the available tools change, with Files also one Up Arrow away.
        menu.addItem(.separator())
        menu.addItem(addItem(L10n.composerAddPhotos(), .photoOnRectangle, #selector(addChosen(_:)), tag: 1))
        let files = addItem(L10n.composerAddFromComputer(), .doc, #selector(addChosen(_:)))
        files.image = IconOutline.laptop.image(side: ComposerLayout.addMenuGlyph)
        if let key = ShortcutBindings.shared.keys(for: ComposerShortcuts.upload).first {
            files.keyEquivalent = key.key
            files.keyEquivalentModifierMask = key.modifiers.mask
        }
        menu.addItem(files)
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

    /// + opens the Add menu as Slack's card above the circle, which shows its pressed fill while the card is open
    /// (DESIGN.md 3.11.7).
    @objc private func openAddMenu(_ sender: Any?) {
        showAddMenuOpen(true)
        let card = MenuCard.show(addMenu(), from: plusButton, placement: .aboveLeading(ComposerLayout.addMenuLead), least: ComposerLayout.addMenuWidth) {
            [weak self] _ in self?.showAddMenuOpen(false)
        }
        card?.doubleClickTrigger = { [weak self] point in
            guard let self, plusButton.bounds.contains(plusButton.convert(point, from: nil)) else { return }
            chooseAttachments()
        }
        if card == nil { showAddMenuOpen(false) }
    }

    /// While its menu is open Slack's + becomes a × on a brighter circle.
    private func showAddMenuOpen(_ open: Bool) {
        installedFormatting?.menuOpen = open
        ComposerToolMotion.rotateAdd(plusButton, open: open)
        plusButton.isOn = open
        plusButton.image = open ? IconOutline.close.image(side: ComposerLayout.addMenuCloseSide) : IconOutline.attach.image()
        plusDisc.fill = open ? .composerAddOpenFill : .composerAddFill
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
        if let composer, formatting.editor(in: composer.window) != nil {
            composer.window?.makeFirstResponder(composer.textView)
            if !usesLargeText && !compactFormatting {
                setFormattingShown(true)
                return
            }
        }
        guard usesLargeText || compactFormatting else {
            let expand = !formattingShown
            if !expand, let view = composer?.textView, view.selectedRange().length > 0 {
                selectionTools = .dismissed
            }
            setFormattingShown(expand)
            layoutSubtreeIfNeeded()
            if formattingShown, FormKit.window(of: self) != nil, !ComposerToolMotion.reduced {
                let reveal = CABasicAnimation(keyPath: "opacity")
                reveal.fromValue = 0.55
                reveal.toValue = 1
                reveal.duration = 0.10
                reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
                formattingRow.layer?.add(reveal, forKey: "showFormatting")
            }
            return
        }
        let menu = NSMenu(title: L10n.composerFormatting())
        menu.autoenablesItems = false
        let paragraph = menu.addItem(withTitle: L10n.composerParagraphMenu(), action: nil, keyEquivalent: "")
        paragraph.submenu = formattingRow.paragraphMenu()
        let active = composer?.textView.formatsCoveringSelection() ?? []
        let style = composer?.textView.paragraphStyleCoveringSelection() ?? .paragraph
        for (index, format) in ComposerFormat.allCases.enumerated() {
            let item = menu.addItem(withTitle: format.commandName, action: #selector(applyMenuFormat(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = format.isAvailable(active: active, paragraph: style)
            item.state = active.contains(format) ? .on : .off
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: formattingButton.bounds.height), in: formattingButton)
    }

    @objc private func applyMenuFormat(_ sender: NSMenuItem) {
        let formats = ComposerFormat.allCases
        guard formats.indices.contains(sender.tag), let view = composer?.textView else { return }
        view.applyFormat(formats[sender.tag], sender: sender)
    }

    @objc private func openEmoji(_ sender: Any?) {
        composer?.openEmojiPicker(from: emojiButton, preferences: formatting)
    }

    private func findOtherDrafts() {
        otherDrafts = (0, nil)
        guard let key = composer?.draftKey else { return }
        for (destination, count) in draftCounts where destination.account == key.account && destination.room == key.room && destination != key {
            otherDrafts.count += count
            otherDrafts.only = otherDrafts.count == 1 ? destination : nil
        }
    }

    private func updateDraftCount() {
        // Keep the slot while addressing a new message, but never offer a channel's drafts
        // until there is a channel to open.
        let hasRoom = composer?.model.room != nil
        let hasDraft = composer?.pollForDraft != nil || sendability.hasText || (!showingSubmittedFiles && !chips.isEmpty)
        resumedDraft = hasDraft && composer?.earlierMessage == nil && (resumedDraft || composer?.changedByPerson == false)
        let inThisBox = (hasDraft ? 1 : 0) + (composer?.earlierMessage?.count ?? 0)
        let count = hasRoom ? otherDrafts.count + inThisBox : (restingDraft == nil ? 0 : 1)
        let reply = count == 1 && resumeReply != nil && composer?.draftKey?.thread == .main ? otherDrafts.only : nil
        guard shownDraftCount != count || replyToResume != reply else { return }
        replyToResume = reply
        shownDraftCount = count
        draftsButton.tint = count == 0 ? .composerFormatQuietGlyph : (reply == nil ? .iconButtonGlyph : .link)
        draftsButton.ignoresHover = count == 0
        draftsButton.isEnabled = count > 0
        let draftCount = hasRoom ? L10n.composerSeveralDrafts(count: count) : L10n.draftsPageTabDrafts()
        let label = reply == nil ? draftCount : L10n.newMessageResumeDraft()
        draftsButton.slackTooltip = SlackTooltip(label, delay: ComposerToolMotion.tooltipDelay)
        draftsButton.setVoiceOverLabel(label)
    }

    @objc private func showDrafts() {
        guard draftsButton.isEnabled else { return }
        if let replyToResume, let resumeReply {
            resumeReply(replyToResume)
        } else if let menu = draftMenu() {
            _ = MenuCard.show(menu, from: draftsButton, placement: .aboveLeading(0), least: 204)
        } else {
            openDrafts?()
        }
    }

    private struct DraftChoice {
        let owner: ComposerController
        let messages: EarlierMessage
    }

    /// Keep a choice local to the conversation. Merely looking at a draft here never
    /// changes the active message, sends anything, or gives another draft its files.
    func draftMenu() -> NSMenu? {
        guard let composer, composer.canChangeDraft else { return nil }
        let menu = NSMenu()
        if let messages = composer.earlierMessage {
            let choice = DraftChoice(owner: composer, messages: messages)
            let writing = !composer.textView.string.isEmpty || !composer.attachments.isEmpty || composer.pollForDraft != nil
            for index in (writing ? -1 : 0)..<messages.count {
                let excerpt: UserText
                let poll: Bool
                if index < 0 {
                    excerpt = ComposerReplyPreview.excerpt(composer.textView.document, files: composer.selectedFiles?.names ?? [])
                    poll = composer.pollForDraft != nil
                } else {
                    guard let draft = messages.entry(at: index) else { continue }
                    excerpt = ComposerReplyPreview.excerpt(draft.document, files: draft.position?.fileNames ?? [])
                    poll = draft.position?.poll != nil
                }
                let title = poll ? L10n.previewPoll(question: excerpt) : excerpt.revealForDisplay()
                let item = menu.addItem(withTitle: title.isEmpty ? L10n.draftsPageEditDraft() : title, action: #selector(chooseDraft(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = choice
                item.tag = index
                item.identifier = MenuCard.option
                item.state = index < 0 ? .on : .off
            }
            menu.addItem(.separator())
            if !composer.attachments.isEmpty, !composer.earlierHasExtras, composer.pollForDraft == nil {
                // Keep the explicit option to use an earlier text as a caption.
                let combine = menu.addItem(withTitle: L10n.composerJoinEarlierDraft(), action: #selector(combineDrafts(_:)), keyEquivalent: "")
                combine.target = self
                combine.representedObject = choice
            }
        } else if composer.canSetDraftAside {
            let separate = menu.addItem(withTitle: L10n.composerSetDraftAside(), action: #selector(setAside(_:)), keyEquivalent: "")
            separate.target = self
            separate.representedObject = composer
            separate.image = draftsButton.image
        } else {
            return nil
        }
        let page = menu.addItem(withTitle: L10n.draftsPageTitle(), action: #selector(openDraftsPage(_:)), keyEquivalent: "")
        page.target = self
        page.image = SlackGlyph.draftsLink.image(label: L10n.draftsPageTitle())
        return menu
    }

    @objc private func combineDrafts(_ item: NSMenuItem) {
        guard let composer, let choice = item.representedObject as? DraftChoice, choice.owner === composer,
              composer.earlierMessage == choice.messages, composer.canChangeDraft, !composer.earlierHasExtras else { return }
        composer.joinEarlierMessage()
    }

    @objc private func chooseDraft(_ item: NSMenuItem) {
        guard let composer, let choice = item.representedObject as? DraftChoice, choice.owner === composer else { return }
        if item.tag < 0 { composer.window?.makeFirstResponder(composer.textView) }
        else { composer.chooseDraft(item.tag, from: choice.messages) }
    }

    @objc private func setAside(_ sender: AnyObject) {
        guard let source = composer, source.canSetDraftAside else { return }
        if let item = sender as? NSMenuItem, item.representedObject as? ComposerController !== source { return }
        if !source.setDraftAside() { source.setNotice(.draftTooLongToSetAside) }
        source.window?.makeFirstResponder(source.textView)
    }

    @objc private func openDraftsPage(_ sender: NSMenuItem) {
        openDrafts?()
    }

    /// Mention opens suggestions at the writing position.
    @objc private func insertMention(_ sender: Any?) {
        composer?.insertMentionTrigger()
    }

    /// The dedicated writing tools shortcut works even when the toolbar is compact.
    package func moreToolsMenu() -> NSMenu {
        let menu = NSMenu()
        appendWritingTools(to: menu, includeMention: true)
        return menu
    }

    private func appendWritingTools(to menu: NSMenu, includeMention: Bool) {
        menu.autoenablesItems = false
        let commands = menu.addItem(withTitle: L10n.composerCommands(), action: #selector(insertCommand(_:)), keyEquivalent: "")
        commands.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        commands.target = self
        commands.isEnabled = canInsertCommand
        guard includeMention else { return }
        let mention = menu.addItem(withTitle: L10n.composerMention(), action: #selector(insertMention(_:)), keyEquivalent: "")
        mention.image = IconOutline.mention.image(side: ComposerLayout.addMenuGlyph)
        mention.target = self
    }

    /// The overflow cell opens its menu under the cell.
    @objc private func openMoreTools(_ sender: Any?) {
        moreToolsMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: plusButton.bounds.height + 4), in: plusButton)
    }

    /// Commands inserts "/" at the message's start, where commands are recognised, which opens the `/` panel.
    @objc private func insertCommand(_ sender: Any?) {
        guard canInsertCommand, let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("/", replacementRange: NSRange(location: 0, length: 0))
    }

    /// Send sends what Return would; while an input method is composing, it commits the composition first and sends the
    /// committed text (Return there only commits).
    @objc private func sendClicked(_ sender: Any?) {
        if composer == nil, restingDraft?.draft.poll != nil {
            _ = resumePreview()
            return
        }
        let surface = composer == nil ? resumePreview() : self
        guard let surface, let composer = surface.composer else { return }
        if composer.textView.hasMarkedText() {
            composer.textView.commitComposition()
        }
        guard surface.sendability.sends else {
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

    @objc private func removeChip(_ sender: NSButton) {
        let index = sender.tag
        guard !showingSubmittedFiles, chips.indices.contains(index), chips[index].remove === sender else { return }
        let event = focusEvent()
        guard let editor = composer ?? resumePreview()?.composer else { return }
        if let event, event.type == .leftMouseUp || event.type == .leftMouseDown,
            sender.bounds.contains(sender.convert(event.locationInWindow, from: nil)) {
            lastRemoval = (index, event.locationInWindow)
        }
        let focused = editor.window?.firstResponder === sender
        // A wheel gesture can move the current keyboard target out of sight.
        // Reveal it on the first press so removal always has a visible target.
        if focused, !sender.visibleRect.contains(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY)) {
            chipScroll.reveal(chips[index])
            return
        }
        editor.removeAttachment(at: index)
        if focused { editor.window?.makeFirstResponder(editor.textView) }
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

    /// A Paragraph menu item gives the selected paragraphs its style.
    @objc private func paragraphStyleChosen(_ sender: NSMenuItem) {
        guard let view = composer?.textView, let style = ComposerParagraphStyle(rawValue: sender.tag) else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        view.setParagraphStyle(style)
        refreshFormatting()
    }

    // MARK: Window

    /// Follows the text view's every change (marked text included, which the controller never hears of), its selection
    /// and its focus.
    private func observeText(of view: ComposerTextView) {
        textFocused = composer?.window?.firstResponder === view
        view.focusChanged = { [weak view, weak self] focused in
            if focused { self?.installedPoll?.lastAnswer = nil }
            if focused { self?.formatting.showTools(for: nil, in: self?.composer?.window) }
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
        }
        textObservers = [
            NotificationObservation(center: .default, names: [NSTextView.didChangeSelectionNotification], object: view, delivery: .duringPost) { [weak self] in
                self?.refreshFormatting()
                self?.refreshHint()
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
        case .missing, .changed: return nil
        case .selected(let file) where ComposerChipContent.isVideo(file.url):
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
            generator.appliesPreferredTrackTransform = true
            let limit = ComposerAttachmentMetrics.previewPixelLimit
            generator.maximumSize = CGSize(width: limit, height: limit)
            return try? await generator.image(at: .zero).image
        case .selected(let file):
            input = .file(file.url)
        case .image(let data, _):
            input = .data(data)
        }
        guard let target = try? TargetPixels(ComposerAttachmentMetrics.previewPixelLimit), let decoded = try? await ImageDecoder.decode(input, target: target) else {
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
    /// take the focus (`WindowScreenRequest`, which the acceptance runner sets) never becomes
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
        if let notify = onFirstInput, !composer.attachments.isEmpty || !composer.textView.string.isEmpty {
            onFirstInput = nil
            notify()
        }
        refresh()
    }

    /// The poll editor asked to start `poll`: the host starts it and answers the composer.
    package func composer(_ composer: ComposerController, startsPoll poll: PollStartDraft) {
        guard composer === self.composer, let sendPoll else {
            composer.pollNotStarted()
            return
        }
        // Return can come from the shared field editor. Move input off the
        // answer that's about to disappear, without taking focus from another pane.
        if let window = composer.window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           pollRow.fields.contains(where: { $0.currentEditor() === editor }) {
            window.makeFirstResponder(composer.textView)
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

    /// The text's first line on screen while the formatting bar shows.
    package func composerTextTopOnScreen() -> CGFloat? {
        guard let window = composer?.window, !glass.isHiddenOrHasHiddenAncestor, installedFormatting?.isHidden == false else {
            return nil
        }
        let top = textScroll.convert(textScroll.bounds, to: nil).maxY
        return window.convertToScreen(CGRect(x: 0, y: top, width: 0, height: 0)).minY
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

/// A read-only projection with the editor's line wrapping, block spacing and height cap.
/// A resumed reply can take over the field without moving any card below it.
@MainActor
package final class ComposerDraftPreview {
    /// Only the account that checked a pill can decide whether its handle is still current.
    package private(set) var mentionHandles: () -> [UserId: Bool] = { [:] }
    /// The snapshot represented by this preview, checked again when an action activates the editor.
    package let draft: DraftListing
    /// The compact and spoken versions share one spoiler-safe description.
    package private(set) lazy var excerpt = ComposerReplyPreview.excerpt(draft.document, files: draft.fileNames).revealForDisplay()
    /// Read-only formatted text laid out by the same view used for editing.
    package let view: ComposerTextView
    /// Attachment descriptions used to reserve the same chip rows as the live editor.
    private let files: [ComposerChipContent]
    /// Last scrollbar decision to keep wrapping stable around the height limit.
    private var trackShown = false

    /// Builds a non-interactive preview of the reply using its formatting and saved position.
    package init(_ draft: DraftListing, typography: ComposerTypography) {
        self.draft = draft
        files = draft.attachments.map { ComposerChipContent(attachment: $0, size: { _ in nil }) }
        view = ComposerTextView(typography: typography)
        view.drawsBackground = false
        view.setAccessibilityIdentifier("thread-draft-preview")
        view.setDocument(draft.document, position: draft.position)
        view.isEditable = false
        view.isSelectable = false
        view.setAccessibilityElement(false)
    }

    /// A newly disambiguated name can wrap to another line. Keep the preview and its future editor in sync.
    package func showMentionHandles(_ handles: [UserId: Bool], whileCurrent current: @escaping () -> Bool) -> Bool {
        mentionHandles = { current() ? handles : [:] }
        let needed = Set(handles.compactMap { $1 ? $0 : nil })
        guard !needed.isEmpty else { return false }
        view.setDocument(draft.document, handles: needed, position: draft.position)
        return true
    }

    /// Reports the full surface height needed to keep the card still on activation.
    package func glassHeight(width: CGFloat, cardHeight: CGFloat, windowHeight: CGFloat?) -> CGFloat {
        measure(glassWidth: width, cardHeight: cardHeight, windowHeight: windowHeight).glassHeight
    }

    /// Computes the available text width and attachment rows before fitting the reply.
    fileprivate func measure(glassWidth: CGFloat, cardHeight: CGFloat, windowHeight: CGFloat?) -> ComposerMeasure {
        let width = max(1, ComposerLayout.textWidth(glassWidth: glassWidth))
        let space = ComposerLayout.EditorSpace(
            fillRows: [], chipRows: ComposerChipContent.rows(of: files, width: width), cardHeight: cardHeight, windowHeight: windowHeight,
            line: view.typography.lineHeight(of: nil), inset: ComposerLayout.bottomInset)
        return ComposerSurfaceView.measureText(view, textWidth: width, space: space, cardHeight: cardHeight, trackShown: &trackShown)
    }
}

/// The glass's measured layout.
struct ComposerMeasure {
    let glassHeight: CGFloat
    /// The part of the laid-out field visible before it scrolls.
    let textHeight: CGFloat
    /// Full height of the same TextKit layout, including the last empty paragraph.
    let documentHeight: CGFloat
    var files = ComposerLayout.FileBand(rows: 0)
    /// Whether the text runs past the editor's limit, which shows Slack's track beside a narrower text column.
    var tracked = false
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
