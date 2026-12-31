package import AppKit
package import FabricComponents
package import FabricAPI
package import FabricPresentation
internal import FabricMedia
internal import FabricProtocol
internal import FabricRichText
package import FabricCore
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricTextLayout

/// One timeline row (ES 1.8.5, 1.8.9): a reusable, layer-backed, manually framed view that only assigns values
/// computed before it was configured.
///
/// The row is one accessibility element with role group, the label of `TimelineRowDescription` (built when an
/// assistive application asks, never ahead), the row's actions as custom actions, and its links and pills as link
/// children. The same actions are in the context menu and the hover bar, and the gap row's button loads history, so
/// no action needs a pointer (C102). A row that gains keyboard or accessibility focus tells the controller, which
/// re-posts focus to the same item's row view after an update that replaced it (attack R1-P16).
package final class TimelineRowView: TranscriptRowChrome {
    /// The growth of the system's context menu this row built last (`menu(for:)`), while it may show.
    private var contextGrowth: MessageMenuGrowth?
    /// The texts other than the message's own.
    private let lines = RowTextView()
    /// The transcript paints the unread label above the table. Standalone rows draw it with their own ink.
    var readMarkerLabelOverlaid = false
    /// The shared date pill, created only when the row shows a divider.
    private var datePill: DatePillView?
    private let messageText = MessageTextView()
    /// The live timeline lends this row its status button while the row owns the newest message.
    private weak var messageReceipt: NSButton?
    private var receiptDrawnAnchor: NSRect?
    private var media: MediaBoxView?
    var tileAnimations: TileAnimationContext? {
        didSet { media?.tileAnimations = tileAnimations }
    }
    /// The target over a file's card or a picture's name line, which opens the file on a click (C42).
    private var openTarget: MessageOverlayTarget?
    /// Tracking shared with the file target and exposed for pointer policy checks.
    let openTargetClick = RowClickTarget()
    /// The full date and time over the message's time, as its tooltip (C40).
    private let timeTip = MessageOverlayTarget(role: .timestamp(afterAnswering: TimelineMessageElement.afterAnswering), tracking: RowClickTarget())
    /// The time's underline while the pointer is on it.
    private let timeUnderline = TimeUnderlineView()
    /// The place of "(edited)", which names the edit's time in its tooltip.
    private let editedTip = PassThroughView.tooltip(frame: .zero)
    /// The file action belongs to the name, leaving the entire picture available to open.
    private(set) var downloadButton: IconButton?
    /// The view over the message's time (its tooltip, and its link where the handler makes times links), for tests that
    /// click it.
    package var timeLink: MessageOverlayTarget {
        timeTip
    }
    /// The message's words, for tests that click or drag on them.
    package var wordsView: NSView {
        messageText
    }
    private var gapButton: KeyStopButton?
    /// The gap row's progress.
    private var spinner: WaitingSpinner?
    /// The failure line's inline fix (DESIGN 3.12.1); not an element of its own: VoiceOver reaches it through Options and
    /// the row's actions.
    private var fixButton: RowFixButton?
    /// The failure line as one accessibility element, "Not delivered, <reason>", whose one child is the Options button,
    /// the failure glyph (DESIGN 3.12.5), framed where the row draws the line now.
    private lazy var failureLine = DrawnGroupElement(view: self) { ($0 as? TimelineRowView)?.failureLineFrame ?? .zero }
    /// The failure line's frame in the row's coordinates.
    private var failureLineFrame = NSRect.zero
    /// The failure line's Delete, Slack's delete beside retry (owner 2026-11-08); not an element of its own either.
    private var deleteButton: KeyStopButton?
    /// The failure glyph in the avatar column, which opens the fix menu: VoiceOver's Options button.
    private var glyphButton: KeyStopButton?
    /// The link after a notice's words (`RowDrawing.inlineAction`): Show Message, or Encryption Settings….
    private var inlineActionButton: KeyStopButton?
    /// Shows or hides the individual events of a grouped activity row.
    private var activityDisclosureButton: KeyStopButton?
    /// A poll's answer buttons, one per answer row, made as a poll needs them (DESIGN C44).
    var pollButtons: [PollOptionButton] = []
    /// A poll's voters' faces, made as a poll needs them and always above the answer buttons (DESIGN C44).
    var pollFaceViews: [AvatarView] = []
    /// One transparent target per answer over its voters' faces, which opens Poll Details (DESIGN C44).
    var pollFaceTargets: [PollFacesTarget] = []
    /// A poll's End Poll… control, while the card offers it.
    var pollEndButton: PollEndButton?
    /// The action of the link after a notice's words, while it shows.
    private var inlineAction: TimelineRowAction?
    /// The Why? popover's content while it shows (tests read it).
    package private(set) var shownWhy: UnreadableWhyController?
    /// The Why? popover while it shows: the row closes it when it is reused for another item or leaves its window (an
    /// account leaving takes its timeline, and so the row, away).
    private var whyCard: CardPopover?
    /// The avatar of a run's first row.
    private let avatar = AvatarView(side: TimelineRowMetrics.avatarSide, surface: .card)
    /// The conversation intro's avatar.
    private var introAvatar: AvatarView?
    /// An invitation's 72 pt intro portrait (DESIGN 3.15.2).
    private var invitationAvatar: AvatarView?
    /// A single focus and pointer target over the portrait, name and profile link.
    private var profileButton: IntroProfileButtonView?
    /// Created only for the single introduction row that needs them.
    private var setupButtons: [(step: IntroSetup, view: ActionButtonView)] = []
    /// The click target over the run's sender picture: opens their profile (3.13.3).
    package let senderPictureTarget = SenderTargetView()
    /// The click target over the run's sender name: opens their profile, underlined while hovered (3.13.3).
    package let senderNameTarget = SenderTargetView()
    /// The tooltip over the "Not encrypted" mark (`RowDrawing.notEncrypted`), and the mark's element for VoiceOver while
    /// it is drawn: an image named by the mark's sentence, so a reader on the shield hears it (D11), as the row's help
    /// also says it.
    private let notEncryptedTip: PassThroughView = {
        /// The tip's own target view.
        let view = PassThroughView()
        view.setAccessibilityElement(false)
        view.setAccessibilityRole(.image)
        view.isHidden = true
        return view
    }()
    /// The person whose profile the intro's button opens.
    private var profilePerson: UserId?
    /// A rich reply's context in the name row.
    let replyContext = ReplyContextView()
    /// A rich reply's quote under the name row.
    let replyQuote = ReplyQuoteView()
    let pills = ReactionPillsView()
    /// The replies bar under a thread root.
    let repliesBar = RepliesBarView()
    /// The link preview cards under a message's text, one view per card shown; views beyond the cards shown are hidden.
    package private(set) var previewCards: [LinkPreviewCardView] = []
    /// Whether the pointer is over the row (the Add Reaction pill shows while it is).
    package private(set) var hovering = false
    /// What the pointer over the row reveals: `rowHover` and a continuation's gutter time (DESIGN C40).
    private var hovered: RowReveal { hovering ? .revealed : .resting }
    private(set) var configuration: TimelineRowConfiguration? {
        didSet {
            cachedTimeTooltip = nil
            cachedEditTooltip = nil
        }
    }
    private var cachedTimeTooltip: SlackTooltip?
    private var cachedEditTooltip: SlackTooltip?
    /// Whether accessibility focus sits on this row.
    private var accessibilityFocus = RowFocus.unfocused
    /// The drawn picture's element while the row lists one (`pictureElement`).
    private var picture: DrawnImageElement?
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Whether the row's message roots the thread open beside the conversation, which tints the row and draws its bar.
    package var thread = ThreadOpening.closed {
        didSet {
            if thread != oldValue {
                needsLayout = true
                applyThreadBar()
                repliesBar.openBeside = thread == .openBeside
            }
        }
    }
    /// Whether a day divider's row leaves its pill to the sticky one over the list (DESIGN C45), keeping its hairline.
    package var dividerPillHidden = false {
        didSet {
            if dividerPillHidden != oldValue {
                needsLayout = true
            }
        }
    }
    /// Whether the table holds keyboard focus, which decides whether the selected row shows a focus ring.
    package var tableKeyboardFocus = RowFocus.unfocused {
        didSet {
            needsDisplay = true
            applyReveal()
        }
    }
    /// The jump flash of a search result opened at this row (3.6.5), if it is that row.
    package private(set) var jumpFlash: JumpFlashPhase?
    /// The display settings the jump flash last changed under (tests and diagnostics): the timeline's, whose Reduce
    /// Motion decides whether a change fades; nil before the row showed a flash or its end.
    package private(set) var jumpOptions: DisplayOptions?
    /// The parts the row frames by hand, mirrored in a right-to-left language.
    private var mirrored = MirroredParts()

    /// An empty row; `configure` fills it.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        timeTip.timestampHelp = { [weak self] in self?.timestampTooltip?.title }
        wantsLayer = true
        // The New line's label overhangs its one-point row (Slack's rule takes no room between two messages).
        clipsToBounds = false
        lines.clipsToBounds = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(lines)
        for target in [senderPictureTarget, senderNameTarget] {
            target.isHidden = true
            target.hideFromVoiceOver()
            target.onOpen = { [weak self] user in
                self?.openSender(user)
            }
            target.onRest = { [weak self] view, user, point in
                // Leave the conversation visible when the pointer rests over
                // the reader's own byline. A click still opens their profile.
                guard let self, let user, let configuration,
                    TimelineRowHeader.header(of: configuration.item.content)?.authorship == .others,
                    let timeline = configuration.handler?.previewTimeline(for: self) else {
                    TimelineHoverPreview.shared.leave(view)
                    return
                }
                // Both routes line up with the portrait. A centred preview covers
                // the neighbouring sidebar or the preceding conversation.
                let picture = senderPictureTarget
                let anchor = picture.isHidden ? view.bounds : view.bounds.union(view.convert(picture.bounds, from: picture))
                TimelineHoverPreview.shared.rest(on: view, target: .user(user), in: timeline, anchor: anchor, alignLeading: true, at: point)
            }
        }
        avatar.isHidden = true
        pills.identifier = nil
        replyContext.isHidden = true
        replyQuote.isHidden = true
        pills.isHidden = true
        repliesBar.isHidden = true
        repliesBar.identifier = NSUserInterfaceItemIdentifier("fabric.part.replies-bar")
        pills.onToggle = { [weak self] key in
            self?.interact(.toggleReaction(key), anchor: nil)
        }
        pills.onAdd = { [weak self] anchor in
            self?.interact(.addReaction, anchor: anchor)
        }
        pills.onViewReactions = { [weak self] in
            self?.perform(.viewReactions)
        }
        pills.onHoverCard = { [weak self] content, view in
            guard let handler = self?.configuration?.handler else {
                HoverCards.immediate(content, view)
                return
            }
            handler.hoverCard(content, over: view)
        }
        repliesBar.onActivate = { [weak self] in
            self?.interact(.openThread, anchor: self?.repliesBar)
        }
        replyContext.onActivate = { [weak self] in
            self?.showOriginal(anchor: self?.replyContext)
        }
        replyQuote.onActivate = { [weak self] in
            self?.showOriginal(anchor: self?.replyQuote)
        }
        messageText.onActivate = { [weak self] target in
            guard let self else { return }
            configuration?.handler?.open(target, from: self)
        }
        messageText.onMentionHover = { [weak self] view, mention in
            guard let self, let mention, let timeline = configuration?.handler?.previewTimeline(for: self) else {
                TimelineHoverPreview.shared.leave(view)
                return
            }
            let leading = if case .user = mention.target { true } else { false }
            TimelineHoverPreview.shared.rest(on: view, target: mention.target, in: timeline, anchor: mention.anchor, alignLeading: leading)
        }
        messageText.onPlainClick = { [weak self] in
            guard let self else {
                return
            }
            _ = configuration?.handler?.messageClicked(self)
        }
        messageText.onDragAcross = { [weak self] point in
            guard let self, let handler = self.configuration?.handler else {
                return false
            }
            return handler.dragSelection(from: self, to: point)
        }
        messageText.onSelectionBegan = { [weak self] in
            guard let self else {
                return
            }
            self.configuration?.handler?.selectionBegan(in: self)
        }
        messageText.onDragEnded = { [weak self] in
            self?.configuration?.handler?.dragSelectionEnded()
        }
        messageText.onCopySpan = { [weak self] in
            self?.configuration?.handler?.copySpanningSelection() ?? false
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        installChrome(below: lines)
    }

    /// Shows the jump flash in `phase` (nil: none), the matched words on `searchMatchFill`: a phase change after the
    /// first fades over `quick`, at once under Reduce Motion.
    package func showJump(_ phase: JumpFlashPhase?, marks: [String], options: DisplayOptions) {
        // An adjacent Find can mark words before a particular row is chosen.
        messageText.matches = marks
        guard phase != jumpFlash else {
            return
        }
        let fades = jumpFlash == .flashing && phase == .ended && options.motion != .reduced
        let fade = fades ? FabricMotion.animation(for: .quick, property: .opacity, options: options) : nil
        fade?.fromValue = 1
        fade?.toValue = 0
        jumpFlash = phase
        jumpOptions = options
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyJump(fadeOut: fade)
        CATransaction.commit()
    }

    /// The flash's tint and leading bar for the current phase.
    private func applyJump(fadeOut: CABasicAnimation? = nil) {
        showJumpChrome(jumpFlash == .flashing, tint: FabricColor.color(.jumpFlashTint), bar: FabricColor.color(.jumpFlashBar), fadeOut: fadeOut)
        applyThreadBar()
    }

    /// The open thread root's accent at the leading edge.
    private func applyThreadBar() {
        // A deleted root keeps only its open-thread tint, with no leading bar, as Slack's does.
        let deleted = configuration.map { HoverBarCells.isDeletedRoot($0.item) } ?? false
        showThreadChrome(thread == .openBeside && rowTakesHover && !deleted && jumpFlash != .flashing, ink: FabricColor.color(.threadRootBar))
    }

    /// The parts `layout()` frames from the row's left edge and then mirrors in a right-to-left language.
    private var parts: [NSView] {
        ([
            avatar, introAvatar, invitationAvatar, profileButton, messageText, media, gapButton, spinner, fixButton, deleteButton, glyphButton, replyContext, replyQuote, pills,
            repliesBar, inlineActionButton, activityDisclosureButton, pollEndButton, senderPictureTarget, senderNameTarget, openTarget, timeTip, notEncryptedTip, timeUnderline, downloadButton,
            editedTip,
        ] as [NSView?]).compactMap { $0 } + previewCards + pollButtons + pollFaceViews + pollFaceTargets + setupButtons.map(\.view)
    }

    /// The direction changed: the row lays its parts out again, and the parts that place their own contents (the lines,
    /// the reply context and quote, the reaction pills and the replies bar) take the direction with it.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            ([lines, replyContext, replyQuote, pills, repliesBar] + previewCards as [NSView]).forEach {
                $0.userInterfaceLayoutDirection = self.userInterfaceLayoutDirection
                $0.needsLayout = true
                $0.needsDisplay = true
            }
            needsLayout = true
        }
    }

    /// The flash follows the appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyJump()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The background is set on the layer, never drawn.
    package override var wantsUpdateLayer: Bool {
        true
    }

    /// How many times the view was given a configuration: a row whose content did not change keeps its count across an
    /// update (tests read it, `RowRedrawProbe`).
    package private(set) var configurationCount = 0

    package var item: TimelineItem? {
        configuration?.item
    }

    /// The message text view (tests and the controller's preparation pass).
    package var textView: MessageTextView {
        messageText
    }

    package func mountMessageReceipt(_ button: NSButton?) {
        guard messageReceipt !== button else { return }
        if let messageReceipt, Tooltips.shared.target === messageReceipt { Tooltips.shared.dismiss() }
        messageReceipt?.removeFromSuperview()
        messageReceipt = button
        if let button {
            button.isHidden = true
            addSubview(button, positioned: .above, relativeTo: nil)
            placeMessageReceipt()
        }
    }

    private func placeMessageReceipt() {
        guard let button = messageReceipt else { return }
        guard inlineEditor == nil, let anchor = receiptAnchor else {
            button.isHidden = true
            return
        }
        let mirror = LayoutMirror(self)
        var frame = mirror(MessageReceiptLayout.frame(beside: mirror(anchor), contentWidth: contentWidth))
        if let avatarFrame, frame.intersects(avatarFrame), !timeTip.isHidden {
            frame = mirror(MessageReceiptLayout.frame(beside: mirror(timeTip.frame), contentWidth: contentWidth))
        }
        button.frame = frame
        button.isHidden = !bounds.contains(frame)
    }

    /// Uses the last visible part of the body, before the message's reactions, replies and other actions.
    private var receiptAnchor: NSRect? {
        if let preview = previewCards.last(where: { !$0.isHidden }) { return preview.frame }
        if let mediaFrame { return mediaFrame }
        if !messageText.isHidden, let text = messageText.text, let line = text.lines.last(where: { $0.metrics.width > 0 }) {
            var anchor = NSRect(x: line.origin.x, y: line.top, width: line.metrics.width, height: line.bottom - line.top)
            // The block background spans the column, even for a single short command.
            for decoration in text.decorations where decoration.kind == .inlineCode {
                for box in decoration.rects {
                    let rect = NSRect(x: box.x, y: box.y, width: box.width, height: box.height)
                    if rect.intersects(anchor) { anchor = anchor.union(rect) }
                }
            }
            return convert(anchor, from: messageText)
        }
        return receiptDrawnAnchor.map { LayoutMirror(self)($0) }
    }

    /// The short texts drawn (tests read them back).
    package var drawnLines: [RowLine] {
        if let pill = datePill?.presentation.pill {
            return [RowLine(text: pill.label, frame: pill.labelFrame, style: .separator)]
        }
        if readMarkerLabelOverlaid {
            let label = TimelineRowLines.newLineLabel(width: contentWidth)
            let mirror = LayoutMirror(width: contentWidth, direction: userInterfaceLayoutDirection)
            return [label.placed(at: mirror(label.frame))]
        }
        return lines.shownLines
    }

    /// Where the row's words lie, in the row's coordinates: its short texts and its message's lines, each as wide as its
    /// words (the sticky date pill keeps clear of them at rest, C45).
    package var textFrames: [NSRect] {
        let short = drawnLines.filter { !$0.text.isEmpty }.map(\.frame)
        let message = messageText.isHidden ? [] : messageText.lineFrames.map { convert($0, from: messageText) }
        return short + message
    }

    /// Message content and controls that must stay clear of floating dates and actions.
    func overlayObstacles(in band: CGRect) -> [NSRect] {
        var occupied = drawnLines.filter { !$0.text.isEmpty }.map(\.frame) + pillFrames
        if !messageText.isHidden, let text = messageText.text {
            let local = messageText.convert(band, from: self)
            for line in text.lines {
                if line.top >= local.maxY { break }
                guard line.bottom > local.minY else { continue }
                // The line's hit box also includes leading and interline padding.
                let ink = CGRect(x: line.origin.x, y: line.glyphTop, width: line.metrics.width, height: line.metrics.ascent + line.metrics.descent)
                if local.intersects(ink) { occupied.append(convert(ink, from: messageText)) }
            }
        }
        if let mediaFrame { occupied.append(mediaFrame) }
        if let openTargetFrame { occupied.append(openTargetFrame) }
        if !repliesBar.isHidden { occupied.append(repliesBar.frame) }
        for preview in previewCards where !preview.isHidden { occupied.append(preview.frame) }
        for option in pollButtons where !option.isHidden { occupied.append(option.frame) }
        if let messageReceipt, !messageReceipt.isHidden { occupied.append(messageReceipt.frame) }
        return occupied
    }

    /// The picture of `card` under `item`'s message as the media viewer opens it (C71): the page's image the card draws,
    /// named by the page's title, else its site; nil for a card that draws no image.
    static func linkPicture(of card: LinkPreviewCard, on item: TimelineItem) -> MediaItem? {
        guard let picture = card.picture, let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return MediaItem.linkPicture(of: header, uri: picture.uri, size: picture.size, title: card.title ?? card.site)
    }

    /// The tooltip over a media row's box: a sticker's body, its description, as hovering a sticker shows it (C42); none
    /// over a picture or video, whose name line above it already says it.
    static func mediaToolTip(of item: TimelineItem) -> String? {
        guard case .media(let media) = item.content, media.kind == .sticker else {
            return nil
        }
        let body = media.body.revealForDisplay().trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    private func placeDownload(in frame: CGRect) {
        let button: IconButton
        if let downloadButton {
            button = downloadButton
        } else {
            button = IconButton(symbol: SymbolUse(.squareAndArrowDown, 16), label: L10n.messageMenuSaveToFile(), shape: .messageAction)
            button.target = self
            button.action = #selector(downloadFile)
            // VoiceOver reaches Save to File through the message's own actions.
            button.hideFromVoiceOver()
            downloadButton = button
        }
        button.frame = frame
        button.isHidden = false
    }

    @objc private func downloadFile() {
        guard let configuration, configuration.handler?.offersDownloads == true,
            TimelineRowAction.available(for: configuration.item, in: configuration.context).contains(.saveToFile)
        else { return }
        perform(.saveToFile)
    }

    /// Whether the time shows its hover underline (tests read it).
    var timeUnderlined: Bool { timeUnderline.isHovered }

    /// The message's time's tooltip and where it lies in the row, while the row shows one (tests read it).
    package var timeToolTip: (frame: NSRect, text: String)? {
        guard !timeTip.isHidden, let text = timestampTooltip?.title else {
            return nil
        }
        return (timeTip.frame, text)
    }

    /// The place of "(edited)" while the row draws it (tests point at it).
    package var editedTipFrame: NSRect? {
        editedTip.isHidden ? nil : editedTip.frame
    }

    /// The target over a file's card or a picture's name line while it shows (tests click it).
    package var openTargetFrame: NSRect? {
        guard let openTarget, !openTarget.isHidden else { return nil }
        return openTarget.frame
    }

    /// The media box (tests read its pointer shape and click it).
    package var mediaBox: MediaBoxView {
        if let media { return media }
        let box = MediaBoxView()
        box.isHidden = true
        box.tileAnimations = tileAnimations
        box.onAction = { [weak self] in self?.mediaTileAction() }
        media = box
        return box
    }

    var visibleMediaBox: MediaBoxView? {
        guard let media, !media.isHidden else { return nil }
        return media
    }

    /// The gap row's button title, when it shows one.
    package var gapButtonTitle: String? {
        gapButton.flatMap { $0.isHidden ? nil : $0.title }
    }

    /// Whether the gap row's spinner is spinning (tests read it).
    package var gapSpinnerSpins: Bool {
        spinner?.isSpinning == true
    }

    /// The failure line's inline fix button, while it shows one (tests press it).
    package var inlineFixButton: NSButton? {
        fixButton.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The failure line's Delete, while it shows (tests press it).
    package var inlineDeleteButton: NSButton? {
        deleteButton.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The link after a notice's words, while it shows (tests press it): Show Message or Encryption Settings….
    package var inlineActionControl: NSButton? {
        inlineActionButton.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The failure glyph's button, while it shows (tests read its accessibility and press it).
    package var fixOptionsButton: NSButton? {
        glyphButton.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The fix menu of an unsent message (DESIGN 3.12.3, owner 2026-11-08): its fixes, Delete Message and Copy, then the
    /// More actions menu's last section, the delivery row with where it stands ("Not delivered · Limit reached") and the
    /// full reason; nil on every other row.
    package var fixMenu: NSMenu? {
        guard let configuration,
            let fixes = SendingFixes.of(configuration.item, serverSupportAvailable: configuration.context.serverSupportAvailable)
        else {
            return nil
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in fixes.actions {
            menu.addItem(menuItem(for: action))
        }
        MessageMenuReceipts.appendDelivery(of: configuration.item, to: menu)
        return menu
    }

    /// The marks drawn (tests read them back).
    package var drawnMarks: [RowMark] {
        lines.shownMarks
    }

    /// Where another view can place metadata after the laid-out sender line.
    private(set) var senderLine: RowDrawing.SenderLine?

    /// The message's text and its reactions, each as a frame in the window while it shows (the in-app driver's `rows`
    /// read, `SuiteRows`): a row can tell that the reactions sit under their own message's text at every frame of a
    /// resize (the owner's report of 2026-11-17: reactions jumped to wrong places during a live resize).
    package var partsInWindow: [(name: String, frame: NSRect)] {
        /// The parts shown, by name.
        var parts: [(name: String, frame: NSRect)] = []
        if !messageText.isHidden {
            parts.append((name: "text", frame: messageText.convert(messageText.bounds, to: nil)))
        }
        if !pills.isHidden {
            parts.append((name: "reactions", frame: pills.convert(pills.bounds, to: nil)))
        }
        if let media = visibleMediaBox, !media.visibleRect.isEmpty {
            parts.append(contentsOf: media.drawnImage.flatMap(Self.pictureSample).map { [self.picturePart($0, media: media)] } ?? [])
            if media.offersPlay, media.playButton.image != nil, !media.playButton.visibleRect.isEmpty {
                parts.append((name: "picture playback control", frame: media.playButton.convert(media.playButton.bounds, to: nil)))
            }
        }
        return parts
    }

    /// The attachment's record, using the frame assigned to the picture layer.
    private func picturePart(_ sample: String, media: MediaBoxView) -> (name: String, frame: NSRect) {
        let kind: String = if case .animation = media.shown { "animation" } else { "still" }
        return (name: "picture \(kind) \(sample)", frame: media.convert(media.pictureFrame ?? media.bounds, to: nil))
    }

    /// The centre pixel of the attached frame for the in-app driver. Its fixture uses solid colours.
    private static func pictureSample(_ image: CGImage) -> String? {
        NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2)
            .flatMap { $0.usingColorSpace(.sRGB) }.map(Self.rgb)
    }

    /// The three sRGB components as bytes.
    private static func rgb(_ color: NSColor) -> String {
        "\(Int((color.redComponent * 255).rounded())),\(Int((color.greenComponent * 255).rounded())),\(Int((color.blueComponent * 255).rounded()))"
    }

    /// The lines and marks drawn now, each with its frame in the window: a mark named by its shape as Swift describes it
    /// (the in-app driver's `rows` read, `SuiteRows`).
    package var drawnInWindow: (lines: [(text: String, frame: NSRect)], marks: [(shape: String, frame: NSRect)]) {
        /// The view that draws them.
        let view = lines
        /// Its lines in the window.
        let shown = view.shownLines.map { (text: $0.text, frame: view.convert($0.frame, to: nil)) }
        /// Its marks in the window.
        let marks = view.shownMarks.map { (shape: String(describing: $0.shape), frame: view.convert($0.frame, to: nil)) }
        return (shown, marks)
    }

    /// Whether the row shows an avatar (tests read it).
    package var showsAvatar: Bool {
        !avatar.isHidden
    }

    /// Whether the row draws itself highlighted now: its fill or its keyboard focus ring, as its layer shows them (tests
    /// read what is drawn, not the row's state).
    package var drawsHighlight: Bool {
        updateLayer()
        return showsSelectionChrome
    }

    /// The run's avatar's frame in the row while it shows (tests click it).
    package var avatarFrame: NSRect? {
        avatar.isHidden ? nil : avatar.frame
    }

    /// The visible message or introduction portrait, in the row's coordinates.
    var visiblePortraitFrame: NSRect? {
        if let introAvatar, !introAvatar.isHidden { return introAvatar.frame }
        if let invitationAvatar, !invitationAvatar.isHidden { return invitationAvatar.frame }
        return avatarFrame
    }

    /// A media row's box frame in the row while it shows (tests click it).
    package var mediaFrame: NSRect? {
        visibleMediaBox?.frame
    }

    /// The first reaction pill's frame in the row while pills show (tests click it).
    package var firstPillFrame: NSRect? {
        guard !pills.isHidden, let pill = pills.buttons.first else {
            return nil
        }
        return convert(pill.bounds, from: pill)
    }

    /// Every reaction pill's frame in the row while pills show, in order, display pills included (tests rest the pointer
    /// on them and read the tooltip the window's hit test finds there).
    package var pillFrames: [NSRect] {
        guard !pills.isHidden else {
            return []
        }
        return pills.pills.map { convert($0.bounds, from: $0) }
    }

    /// The words the pointer finds resting at `point` (window coordinates): those of the hover card of the reaction pill
    /// whose rectangle holds the point (`HoverCard`); nil where no pill of this row lies.
    package func pillToolTip(at point: CGPoint) -> String? {
        guard !pills.isHidden else {
            return nil
        }
        return pills.toolTip(at: pills.convert(point, from: nil))
    }

    /// What the run's avatar shows (tests read it): the sender's photo once decoded, else their default avatar.
    package var avatarContent: AvatarContent? {
        avatar.isHidden ? nil : avatar.content
    }

    /// What the conversation intro's avatar shows (tests read it).
    package var introAvatarContent: AvatarContent? {
        if let introAvatar, !introAvatar.isHidden { return introAvatar.content }
        if let invitationAvatar, !invitationAvatar.isHidden { return invitationAvatar.content }
        return nil
    }

    /// The direct intro's View Profile button, while it shows (tests hover and press it).
    package var viewProfileButton: IntroProfileButtonView? {
        profileButton?.isHidden == false ? profileButton : nil
    }

    /// The row's parts with a hover look of their own (`ListPointerLight`): the one under a still pointer after a scroll
    /// is found among these, so no other row is looked at.
    package var pointerParts: [any PointerFollowing] {
        var controls: [any PointerFollowing] = [senderNameTarget, repliesBar]
        if let button = viewProfileButton { controls.append(button) }
        return controls + previewCards + (pills.isHidden ? [] : pills.pointerParts)
    }

    /// Takes `context` as the row's context without configuring it again, laying it out or drawing it: the row's menu
    /// and its actions for assistive applications read the context when they are asked for (`messageMenu`,
    /// `accessibilityCustomActions`), so a change of what the row offers (the room's rules read after the rows, a
    /// capability changed) needs nothing more. A row whose drawing follows what it offers (`drawsWhatItOffers`) is
    /// configured instead.
    package func take(_ context: TimelineRowContext) {
        configuration = configuration?.with(context: context)
    }

    /// Whether `item`'s row draws something that follows what it offers in `context` and not in `other`: its reaction
    /// pills, whose gating follows the room's rules; a poll's voting and its End Poll…; a picture, file or location that
    /// opens on a click;
    /// and every row when the list moves to another thread (a root draws its replies as a divider in its own card).
    package static func drawsWhatItOffers(_ item: TimelineItem, changedFrom other: TimelineRowContext, to context: TimelineRowContext) -> Bool {
        if other.thread != context.thread {
            return true
        }
        if case .poll(let poll) = item.content,
            PollCard.voting(of: poll, context: other) != PollCard.voting(of: poll, context: context)
                || PollCard.ending(of: item, context: other) != PollCard.ending(of: item, context: context)
        {
            return true
        }
        if let reactions = TimelineRowHeader.header(of: item.content)?.reactions, !reactions.isEmpty,
            ReactionGating.of(other) != ReactionGating.of(context)
        {
            return true
        }
        return TimelineRowAction.available(for: item, in: other).contains(.open) != TimelineRowAction.available(for: item, in: context).contains(.open)
    }

    /// Shows `configuration`, replacing whatever the row showed.
    package func configure(_ configuration: TimelineRowConfiguration) {
        configurationCount &+= 1
        let sameRow = self.configuration?.item == configuration.item
        let sameIdentity = self.configuration?.item.id == configuration.item.id
        let animateReactions = sameIdentity && FormKit.window(of: self) != nil && !visibleRect.isEmpty && !isHiddenOrHasHiddenAncestor
        if !sameIdentity {
            openTargetClick.cancel()
            pills.reset()
            mountMessageReceipt(nil)
        }
        self.configuration = configuration
        let kind = TimelineRowMetrics.kind(of: configuration.item)
        identifier = kind.reuseIdentifier
        messageText.isHidden = kind != .message && kind != .echo && kind != .roomChange
        messageText.ownMention = Self.ownMention(in: configuration.item)
        messageText.keywords = Self.keywords(in: configuration.item)
        if kind == .roomChange || Self.pendingLook(of: configuration.item) == .shown {
            // A room change's sentence is grey, as Slack's (`messages/034`); so is an echo's pending text (3.12.1).
            messageText.textRole = .metaText
        } else {
            messageText.textRole = configuration.item.transcriptBodyRole.transcriptBodyInk
        }
        // The same row, unchanged, laid out again (a resize) keeps the text view's selection and pictures; another row,
        // or a changed one, starts afresh.
        if case .message(let message) = configuration.item.content {
            messageText.copyDocument = message.document
        } else {
            messageText.copyDocument = nil
        }
        if sameRow {
            messageText.reflow(configuration.prepared)
        } else {
            messageText.show(configuration.prepared)
        }
        if case .media(let box) = kind {
            let media = mediaBox
            media.isHidden = false
            if case .media(let item) = configuration.item.content, item.kind == .video {
                media.setVideo(true, info: item.media.info)
            } else {
                media.setVideo(false, info: nil)
            }
            media.show(box: box, shown: configuration.shownMedia, name: Self.fileName(of: configuration.item))
        } else {
            media?.isHidden = true
        }
        // One click opens a picture, a video or a file where the message offers Open, as Slack's do (C42, 3.26.1).
        let opens: (() -> Void)? = pressAction == .open ? { [weak self] in self?.perform(.open) } : nil
        media?.onOpen = opens
        openTarget?.onActivate = opens
        media?.toolTip = Self.mediaToolTip(of: configuration.item)
        configureGap(configuration)
        configureInteractions(configuration, reactionMotion: animateReactions ? configuration.motion : nil)
        configurePreviews(configuration)
        needsLayout = true
        needsDisplay = true
    }

    /// Updates geometry without reconfiguring the row's content or actions.
    func reflow(_ item: TimelineItem, prepared: PreparedText?, measurement: TimelineRowMeasurement, columnWidth: CGFloat) -> Bool {
        guard configuration?.item == item else { return false }
        configuration?.prepared = prepared
        configuration?.textHeight = prepared?.measurement.height ?? 0
        configuration?.columnWidth = columnWidth
        configuration?.measurement = measurement
        if !messageText.isHidden { messageText.reflow(prepared) }
        needsLayout = true
        needsDisplay = true
        return true
    }

    /// A standalone card measured this row at its current column width.
    package func setMeasurement(_ measurement: TimelineRowMeasurement) {
        guard configuration != nil, configuration?.measurement != measurement else {
            return
        }
        configuration?.measurement = measurement
        needsLayout = true
    }

    /// Shows the configuration's link preview cards, a view per card, hiding the views it no longer needs.
    private func configurePreviews(_ configuration: TimelineRowConfiguration) {
        let cards = TimelineRowMetrics.kind(of: configuration.item) == .message ? configuration.previews : []
        while previewCards.count < cards.count {
            let view = LinkPreviewCardView()
            addSubview(view)
            previewCards.append(view)
        }
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: contentWidth)
        for (index, view) in previewCards.enumerated() {
            guard cards.indices.contains(index) else {
                view.isHidden = true
                view.clear()
                continue
            }
            let card = cards[index]
            view.isHidden = false
            view.show(card, layout: LinkPreviewCardLayout(card, column: textWidth, scale: configuration.previewScale))
            view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            let item = configuration.item
            view.onOpen = { [weak self] in
                self?.configuration?.handler?.openPreview(card.url, on: item)
            }
            view.onOpenPicture = Self.linkPicture(of: card, on: item).map { picture in
                { [weak self, weak view] in
                    self?.configuration?.handler?.interact(.openLinkPicture(picture), on: item, anchor: view)
                }
            }
            view.onHide = { [weak self] in
                self?.configuration?.handler?.hidePreview(card.url, on: item)
            }
        }
    }

    /// Frames the preview cards under the message's text, each with the space above it.
    private func layoutPreviews(textBottom: CGFloat, textWidth: CGFloat) {
        var top = textBottom
        for view in previewCards where !view.isHidden {
            guard let card = view.card else {
                continue
            }
            let layout = LinkPreviewCardLayout(card, column: textWidth, scale: configuration?.previewScale ?? .standard)
            top += LinkPreviewCardLayout.above
            view.show(card, layout: layout)
            view.frame = NSRect(origin: NSPoint(x: TimelineRowMetrics.textLeading, y: top), size: layout.size)
            top += layout.size.height
        }
    }

    /// Assigns prepared lines that arrived after the row was configured.
    package func showPrepared(_ text: PreparedText?) {
        guard let configuration else {
            return
        }
        self.configuration = configuration.with(prepared: text)
        messageText.show(text)
        // The text's view takes the lines' own height, which the configuration's measured height may not have known.
        needsLayout = true
    }

    /// Assigns a decoded image that arrived after the row was configured.
    package func showImage(_ image: CGImage?) {
        showTile(image.map(MediaTileShown.picture) ?? .placeholder)
    }

    /// Shows what the row's picture tile shows now (the picture, the preview, Load, or why not), which arrived after the
    /// row was configured; the row's height stays.
    package func showTile(_ shown: MediaTileShown) {
        guard let configuration else {
            return
        }
        self.configuration = configuration.with(shown: shown)
        if case .media(let box) = TimelineRowMetrics.kind(of: configuration.item) {
            media?.show(box: box, shown: shown, name: Self.fileName(of: configuration.item))
        }
    }

    /// The file's name a picture tile shows while it has no picture.
    static func fileName(of item: TimelineItem) -> String {
        guard case .media(let media) = item.content else {
            return ""
        }
        return media.media.fileName(body: media.body.revealForDisplay()).value
    }

    /// Load or Try Again on the picture tile.
    private func mediaTileAction() {
        guard let configuration else {
            return
        }
        configuration.handler?.retryMedia(of: configuration.item)
    }

    /// How many times the row was laid out (tests count it: moving the pointer lays no row out).
    package private(set) var layoutPasses = 0

    /// The number of hover transitions applied to this row.
    package private(set) var hoverLookChanges = 0

    /// How far the New line's label reaches above and below its one-point row.
    static let newLineOverhang: CGFloat = 12

    /// How far the row's content stands in from each side beyond the transcript's own gutter: none in a conversation,
    /// more in a Threads card, whose rows Slack pads further inside the card's edge. The row's coordinates start at the
    /// inset, so every part placed from the row metrics moves with it, and the content is laid out as wide as the row
    /// less both insets; the hover fill still spans the whole row.
    package var sideInset: CGFloat = 0 {
        didSet {
            if sideInset != oldValue {
                needsLayout = true
            }
        }
    }

    /// The width the row's content is laid out in: the row's less its side insets.
    var contentWidth: CGFloat {
        max(bounds.width - 2 * sideInset, 0)
    }

    /// Frames the subviews by hand from the row metrics, left to right; in a right-to-left language the row then mirrors
    /// as a whole (DESIGN.md 3.0, C40): the avatar column and the jump bar at the right edge, the name row, the text
    /// column, the media and the interaction lines measured from it. Each paragraph of the body keeps the direction its
    /// own text gives it (ES 1.7.5).
    package override func layout() {
        super.layout()
        layoutPasses += 1
        if bounds.minX != -sideInset {
            setBoundsOrigin(NSPoint(x: -sideInset, y: bounds.minY))
        }
        guard let configuration else {
            return
        }
        mirrored.begin(parts)
        let width = contentWidth
        let measurement = configuration.measurement
        let textWidth = measurement?.textWidth ?? configuration.columnWidth
            ?? configuration.prepared.map { CGFloat($0.size.width) }
            ?? TimelineRowMetrics.textWidth(inTableOf: width)
        let item = configuration.item
        let isNewLine = TimelineRowMetrics.kind(of: item) == .readMarker
        let drawsOverhang = isNewLine && !readMarkerLabelOverlaid
        clipsToBounds = !drawsOverhang && highlightFrame == nil
        if drawsOverhang {
            // The New line's row is its rule's one point; the label overhangs it above and below, in the row's coordinates.
            let overhang = NSRect(x: 0, y: -Self.newLineOverhang, width: width, height: bounds.height + 2 * Self.newLineOverhang)
            lines.frame = overhang
            lines.bounds = overhang
        } else {
            lines.frame = NSRect(x: 0, y: bounds.minY, width: width, height: bounds.height)
            lines.bounds = NSRect(origin: .zero, size: lines.frame.size)
        }
        // Laid out revealed once; hover and selection only switch whether the revealed parts draw (`applyReveal`).
        let reveal = RowReveal.revealed
        applyReveal()
        let scale: TranscriptScale = TimelineRowMetrics.kind(of: item) == .compact ? .standard : configuration.previewScale
        let upload: CGImage? = if case .preview(let image)? = configuration.tile { image } else { nil }
        var drawing = TimelineRowLines.drawing(
            for: item, width: width, height: bounds.height, context: configuration.context, reveal: reveal, thread: thread, scale: scale, upload: upload)
        let nameRowEnd = drawing.time?.frame.maxX ?? drawing.lines.filter { $0.style == .sender || $0.style == .secondary }.map(\.frame.maxX).max() ?? TimelineRowMetrics.textLeading
        // A rich reply's context follows the time, and the badge slot follows the context (`contextToBadge`), so the
        // shield is never drawn under it.
        let badgeRoom = replyContext.isHidden ? 0 : TimelineRowLines.badgeSlotWidth(of: item)
        let contextWidth = replyContextWidth(after: nameRowEnd, textWidth: textWidth, badgeRoom: badgeRoom)
        if badgeRoom > 0 {
            let slot = nameRowEnd + FabricMetric.timeToContext + contextWidth + FabricMetric.contextToBadge
            drawing = TimelineRowLines.drawing(
                for: item, width: width, height: bounds.height, context: configuration.context, reveal: reveal, thread: thread, badgeSlot: slot, scale: scale, upload: upload)
        }
        senderLine = drawing.senderLine
        placeDatePill(item, context: configuration.context)
        if let shown = drawing.avatar {
            avatar.isHidden = false
            avatar.show(TimelinePeoplePhotos.content(of: shown.photo, user: shown.user, in: configuration.photos))
            avatar.frame = shown.frame
        } else {
            avatar.isHidden = true
        }
        placeSenderTargets(over: drawing)
        placeNotEncryptedTip(over: drawing)
        if let shown = drawing.introAvatar {
            let view = introductionPortrait(invitation: shown.invitation)
            view.isHidden = false
            let photo = shown.photo.flatMap { configuration.photos[PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.introPixels)] }
            view.show(photo.map(AvatarContent.photo) ?? shown.content)
            view.frame = shown.frame
        } else {
            introAvatar?.isHidden = true
            invitationAvatar?.isHidden = true
        }
        if !drawing.setupCards.isEmpty || !setupButtons.isEmpty {
            layoutSetup(drawing.setupCards)
        }
        if let shown = drawing.profileButton {
            let profileButton = introductionProfileButton()
            profileButton.isHidden = false
            profileButton.frame = shown.frame
            profilePerson = shown.person
        } else {
            profileButton?.isHidden = true
            profilePerson = nil
        }
        let textHeight = CGFloat(configuration.prepared?.size.height ?? configuration.textHeight)
        // The text's view reaches into the row's top and bottom space, in the text's own coordinates, so a code box that
        // starts or ends the message keeps its edge there.
        let overhang = TimelineRowMetrics.runBottom
        let contentTop = TimelineRowMetrics.contentTop(of: item, textWidth: textWidth, scale: scale)
        let textViewHeight = textHeight + 2 * overhang
        messageText.frame = NSRect(
            x: TimelineRowMetrics.textLeading, y: contentTop - overhang, width: textWidth, height: textViewHeight)
        messageText.bounds = NSRect(x: 0, y: -overhang, width: textWidth, height: textViewHeight)
        layoutPreviews(textBottom: contentTop + textHeight, textWidth: textWidth)
        if case .media(let box) = TimelineRowMetrics.kind(of: item), let media {
            media.frame = TimelineRowLines.mediaFrame(of: item, textWidth: textWidth, box: TimelineRowMetrics.fitted(box, textWidth: configuration.columnWidth ?? textWidth, within: configuration.mediaBox), scale: scale)
        }
        if let name = drawing.opens, (visibleMediaBox != nil || drawing.documentDownload != nil),
            configuration.handler?.offersDownloads == true, name.width > 0,
            TimelineRowAction.available(for: item, in: configuration.context).contains(.saveToFile) {
            let side = TimelineRowMetrics.downloadSide
            placeDownload(in: drawing.documentDownload ?? CGRect(x: name.maxX + TimelineRowMetrics.downloadGap, y: name.minY - 1, width: side, height: side))
        } else {
            downloadButton?.isHidden = true
        }
        if let time = drawing.time, TimelineRowHeader.header(of: item.content) != nil {
            timeTip.frame = time.frame
            timeTip.isHidden = false
            timeUnderline.part = .name(font: time.font, colour: time.ink)
            timeUnderline.frame = Self.inkFrame(of: time)
            timeUnderline.isHidden = false
            // Where the handler makes a time a link (the Threads tab's cards, a thread card's root), a click on it goes
            // to the message.
            let handler = configuration.handler
            timeTip.onActivate = handler?.timeIsLink(of: item) == true ? { [weak handler] in handler?.timeClicked(of: item) } : nil
            timeTip.setAccessibilityLabel(time.text)
        } else {
            timeTip.isHidden = true
            timeUnderline.isHidden = true
            timeUnderline.showUnderline(false)
        }
        placeEditedTip()
        if let frame = drawing.opens, pressAction == .open {
            let target = openTarget ?? MessageOverlayTarget(role: .media, tracking: openTargetClick)
            if openTarget == nil {
                target.onActivate = { [weak self] in self?.perform(.open) }
                openTarget = target
            }
            target.cardRadius = TimelineRowMetrics.kind(of: item) == .file ? TimelineRowLines.fileCardRadius : nil
            target.frame = frame
            target.isHidden = false
        } else {
            openTarget?.isHidden = true
        }
        if let action = drawing.historyAction {
            gapButton?.frame = action
        }
        if let frame = drawing.spinner {
            spinner?.frame = frame
        }
        layoutFailure(drawing.failure)
        layoutInlineAction(drawing.inlineAction)
        layoutActivityDisclosure(drawing.activityDisclosure)
        layoutPollOptions(drawing.pollOptions)
        layoutPollFaces(drawing.pollFaces, photos: configuration.photos)
        layoutPollFaceTargets(drawing.pollTallies)
        layoutPollEnd(drawing.pollEnd)
        // The interaction lines: the reply context follows the name row's time, the quote sits under the name row and the
        // reactions and the replies bar under the body, above the status line.
        let reactions =
            if let measurement { measurement.reactions }
            else { TimelineRowMetrics.reactionLayout(of: item, textWidth: textWidth) }
        let blocks =
            measurement?.blocksHeight ?? TimelineRowMetrics.blocksHeight(of: item, reactions: reactions, textWidth: textWidth, in: configuration.context.thread)
        let bodyBottom =
            TimelineRowMetrics.kind(of: item) == .compact
            ? TimelineRowMetrics.compactBodyBottom(of: item, in: configuration.context.thread) : (measurement?.height ?? bounds.height) - TimelineRowMetrics.runBottom - blocks
        let lastBodyLine = drawing.lines.last { $0.frame.maxY > contentTop && $0.frame.minY < bodyBottom }
        receiptDrawnAnchor = drawing.opens ?? lastBodyLine.map(Self.inkFrame(of:))
        layoutInteractions(
            nameTop: TimelineRowMetrics.lead(of: item, scale: scale) + TimelineRowMetrics.runTop, nameRowEnd: nameRowEnd, contextWidth: contextWidth, bodyBottom: bodyBottom, textWidth: textWidth,
            reactions: reactions, nameHeight: TimelineRowMetrics.nameLineHeight(at: scale),
            identityHeight: TimelineRowMetrics.identityHeight(of: item, textWidth: textWidth, scale: scale))
        layoutChrome()
        applyThreadBar()
        let mirror = LayoutMirror(self)
        mirrored.end(parts, mirror)
        if case .outgoing(let echo) = item.content, let status = SendingState.pendingText(echo), inlineEditor == nil,
           let anchor = receiptAnchor {
            drawing.showPending(item.placement.followsPendingText ? nil : status, beside: mirror(anchor), width: width, scale: scale)
        }
        lines.show(isNewLine && readMarkerLabelOverlaid ? [] : drawing.lines, marks: drawing.marks)
        attachVisibleParts()
        placeMessageReceipt()
    }

    /// Only a room's first row can need these controls. Keep them for reuse once made.
    private func introductionPortrait(invitation: Bool) -> AvatarView {
        if invitation {
            introAvatar?.isHidden = true
            if let invitationAvatar { return invitationAvatar }
            let view = AvatarView(side: TimelineRowMetrics.invitationAvatarSide, surface: .card)
            invitationAvatar = view
            return view
        }
        invitationAvatar?.isHidden = true
        if let introAvatar { return introAvatar }
        let view = AvatarView(side: TimelineRowMetrics.introAvatarSide, surface: .card)
        introAvatar = view
        return view
    }

    private func introductionProfileButton() -> IntroProfileButtonView {
        if let profileButton { return profileButton }
        let button = IntroProfileButtonView()
        button.target = self
        button.action = #selector(viewProfile(_:))
        button.setVoiceOverLabel(L10n.timelineIntroViewProfile())
        button.identifier = NSUserInterfaceItemIdentifier("fabric.part.intro-view-profile")
        profileButton = button
        return button
    }

    /// Keeps controls for other kinds of messages out of AppKit's mounted view hierarchy.
    private func attachVisibleParts() {
        let parts = parts
        var nextMounted: NSView?
        for part in parts.reversed() {
            if !part.isDescendant(of: self), !part.isHidden {
                addSubview(part, positioned: nextMounted == nil ? .above : .below, relativeTo: nextMounted)
            }
            if part.isDescendant(of: self) {
                nextMounted = part
            }
        }
    }

    /// Shows the inline date or just its rule while the viewport covers or replaces the pill.
    private func placeDatePill(_ item: TimelineItem, context: TimelineRowContext) {
        guard case .daySeparator(let separator) = item.content else {
            datePill?.show(.hidden)
            return
        }
        let view: DatePillView
        if let datePill {
            view = datePill
        } else {
            view = TimelineDatePill.makeView()
            view.menuSource = { [weak self] in self?.configuration?.handler?.datePillActions() ?? [] }
            datePill = view
            addSubview(view, positioned: .above, relativeTo: lines)
        }
        view.frame = bounds
        view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        let label = dividerPillHidden ? nil : DayDividerLabel.text(of: separator, today: context.today, locale: context.locale)
        view.show(view.divider(label: label))
    }

    /// What hover or keyboard selection reveals now: a continuation's gutter time and the hover fill over an open
    /// thread's root.
    private var reveal: RowReveal {
        keyboardSelected ? .revealed : hovered
    }

    /// Whether the arrow keys chose this message and the table holds keyboard focus: a selection draws only then, so one
    /// left when focus moved elsewhere shows nothing (owner, 2026-11-13).
    private var keyboardSelected: Bool {
        isSelected && tableKeyboardFocus == .focused
    }

    /// Draws or hides what hover and selection reveal, laying nothing out.
    private func applyReveal() {
        lines.reveal = reveal
    }

    /// Updates the shared chrome using this message's keyboard and hover states.
    package override func updateLayer() {
        let focused = keyboardSelected
        let highlighted = (hovering && rowTakesHover) || focused
        showSelectionChrome(
            focused: focused, highlighted: highlighted, fill: FabricColor.color(.messageRowHover),
            focus: FabricColor.color(.messageFocusRing))
    }

    /// Whether hover draws on this row: message rows and a deleted thread root in the conversation, never dividers, the
    /// New line, gaps or other system rows (C51). A pin keeps its label and tint during hover.
    private var rowTakesHover: Bool {
        guard let configuration else {
            return false
        }
        let item = configuration.item
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .echo, .media, .file, .notice, .poll: return true
        case .compact: return HoverBarCells.isDeletedRoot(item) && configuration.context.thread == .main
        case .roomChange, .intro, .gap, .daySeparator, .readMarker: return false
        }
    }

    /// Keyboard reading moves the outline and the gutter time. Leave the floating
    /// controls with the pointer or an explicitly opened message menu.
    package override var isSelected: Bool {
        didSet {
            needsDisplay = true
            applyReveal()
        }
    }

    /// Shows the failure line's inline fix, its Delete and the glyph's button where the drawing puts them, or hides them.
    private func layoutFailure(_ controls: FailureControls?) {
        guard let controls else {
            fixButton?.isHidden = true
            deleteButton?.isHidden = true
            glyphButton?.isHidden = true
            return
        }
        if fixButton == nil {
            let button = RowFixButton()
            button.isBordered = false
            button.target = self
            button.action = #selector(inlineFix(_:))
            button.act = { [weak self] in self?.configuration.flatMap { SendingFixes.of($0.item)?.inline } }
            button.hideFromVoiceOver()
            fixButton = button
        }
        if deleteButton == nil {
            let button = KeyStopButton()
            button.isBordered = false
            button.target = self
            button.action = #selector(inlineDelete(_:))
            button.hideFromVoiceOver()
            deleteButton = button
        }
        let glyph: KeyStopButton
        if let glyphButton {
            glyph = glyphButton
        } else {
            glyph = KeyStopButton()
            glyph.isBordered = false
            glyph.isTransparent = true
            glyph.title = ""
            glyph.target = self
            glyph.action = #selector(showFixMenu(_:))
            glyph.setVoiceOverLabel(L10n.timelineFixOptions())
            glyph.toolTip = L10n.timelineFixOptionsHelp()
            glyph.setAccessibilityHelp(L10n.timelineFixOptionsHelp())
            failureLine.setAccessibilityChildren([glyph])
            glyphButton = glyph
        }
        for (candidate, inline) in [(fixButton as KeyStopButton?, controls.fix), (deleteButton, controls.delete)] {
            guard let button = candidate else { continue }
            guard let inline else {
                button.isHidden = true
                continue
            }
            LinkButtonPresentation.setTitle(inline.title, on: button, font: RowLineStyle.failure.font, ink: FabricColor.color(.link))
            // Delete on a held reaction, edit, deletion or room act removes that, never a message: its plain title.
            let title = configuration.map { SendingFixes.title(of: inline.action, on: $0.item) } ?? inline.title
            button.setVoiceOverLabel(inline.action == .deleteUnsent ? title : inline.title)
            button.frame = inline.frame
            button.isHidden = false
        }
        glyph.frame = controls.glyph
        glyph.isHidden = false
        failureLine.setAccessibilityLabel(configuration.flatMap { TimelineRowDescription.failureLineLabel(of: $0.item) })
        let inline = [controls.fix?.frame, controls.delete?.frame].compactMap(\.self)
        failureLineFrame = LayoutMirror(self)(inline.reduce(controls.glyph) { $0.union($1) })
        failureLine.setAccessibilityParent(accessibilityHost)
        glyph.setAccessibilityParent(failureLine)
    }

    /// Shows the link after a notice's words where the drawing puts it, or hides it.
    private func layoutInlineAction(_ control: InlineFix?) {
        inlineAction = control?.action
        guard let control else {
            inlineActionButton?.isHidden = true
            return
        }
        let button = inlineActionButton ?? KeyStopButton()
        if inlineActionButton == nil {
            button.isBordered = false
            button.target = self
            button.action = #selector(performInlineAction(_:))
            inlineActionButton = button
        }
        let inlineActionButton = button
        LinkButtonPresentation.setTitle(control.title, on: inlineActionButton, font: RowLineStyle.failure.font, ink: FabricColor.color(.link))
        inlineActionButton.setVoiceOverLabel(control.title)
        let help =
            switch control.action {
            case .showMessage: L10n.timelineShowMessageHelp()
            case .openInMaps: L10n.timelineOpenInMapsHelp()
            case .explainUnreadable: L10n.timelineUndecryptableWhyHelp()
            case .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac: control.title
            default: L10n.timelineEncryptionSettingsHelp()
            }
        inlineActionButton.toolTip = help
        inlineActionButton.setAccessibilityHelp(help)
        positionLinkButton(inlineActionButton, frame: control.frame, baseline: control.baseline)
        inlineActionButton.isHidden = false
    }

    /// Shows the grouped activity link where the summary's text flow placed it.
    private func layoutActivityDisclosure(_ line: RowLine?) {
        guard let line else {
            activityDisclosureButton?.isHidden = true
            return
        }
        let button = activityDisclosureButton ?? KeyStopButton()
        if activityDisclosureButton == nil {
            button.isBordered = false
            button.activatesFocusedReturn = true
            button.identifier = NSUserInterfaceItemIdentifier("fabric.part.activity-disclosure")
            button.target = self
            button.action = #selector(toggleActivityDisclosure(_:))
            activityDisclosureButton = button
        }
        LinkButtonPresentation.setTitle(line.text, on: button, font: line.font, ink: FabricColor.color(.link))
        button.setVoiceOverLabel(line.text)
        positionLinkButton(button, frame: line.frame, baseline: line.baseline)
        button.isHidden = false
    }

    @objc private func toggleActivityDisclosure(_ sender: Any?) {
        guard let configuration else { return }
        configuration.handler?.toggleActivityRun(configuration.item.id)
    }

    /// Aligns the native button's title with the neighbouring text, on a backing pixel.
    private func positionLinkButton(_ button: KeyStopButton, frame: NSRect, baseline: CGFloat?) {
        button.frame = frame
        if let baseline, let cell = button.cell {
            // AppKit centres the title rect in the button and measures its baseline from the title's top.
            let titleTop = cell.titleRect(forBounds: button.bounds).minY
            let titleBaseline = frame.minY + titleTop + button.firstBaselineOffsetFromTop
            var backing = convertToBacking(NSPoint(x: frame.minX, y: baseline))
            backing.y = backing.y.rounded()
            button.setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY + convertFromBacking(backing).y - titleBaseline))
        }
    }

    /// The failure line's accessibility element, while the row shows one (tests read it).
    package var failureLineElement: NSAccessibilityElement? {
        glyphButton?.isHidden == false ? failureLine : nil
    }

    /// Forgets the item, its lines and its image before the row is reused for another item (ES 1.8.5); the media
    /// interest itself follows the viewport in `TimelineMediaInterest`, not the row, while the text's inline images are
    /// released here with the text.
    package override func prepareForReuse() {
        super.prepareForReuse()
        for anchor in [senderPictureTarget, senderNameTarget, messageText] as [NSView] {
            TimelineHoverPreview.shared.discard(anchor)
        }
        closeWhy()
        mountMessageReceipt(nil)
        receiptDrawnAnchor = nil
        configuration = nil
        senderLine = nil
        readMarkerLabelOverlaid = false
        pills.reset()
        inlineEditor = nil
        dividerPillHidden = false
        thread = .closed
        messageText.show(nil)
        media?.show(box: nil, shown: .placeholder, name: "")
        media?.isHidden = true
        media?.onOpen = nil
        media?.toolTip = nil
        downloadButton?.isHidden = true
        openTargetClick.cancel()
        openTarget?.onActivate = nil
        openTarget?.isHidden = true
        accessibilityFocus = .unfocused
        hovering = false
        applyReveal()
        repliesBar.setHovered(false)
        avatar.isHidden = true
        introAvatar?.isHidden = true
        invitationAvatar?.isHidden = true
        senderPictureTarget.isHidden = true
        senderNameTarget.isHidden = true
        notEncryptedTip.isHidden = true
        notEncryptedTip.toolTip = nil
        profileButton?.isHidden = true
        profileButton?.setHovering(false)
        clearSetup()
        profilePerson = nil
        for button in pollButtons {
            button.isHidden = true
        }
        for face in pollFaceViews {
            face.show(.personNotKnown)
            face.isHidden = true
        }
        for target in pollFaceTargets {
            target.isHidden = true
        }
        pollEndButton?.isHidden = true
        gapButton?.isHidden = true
        spinner?.stopAnimation(nil)
        fixButton?.isHidden = true
        deleteButton?.isHidden = true
        glyphButton?.isHidden = true
        inlineActionButton?.isHidden = true
        activityDisclosureButton?.isHidden = true
        jumpFlash = nil
        jumpOptions = nil
        messageText.matches = []
        clearExtraChrome()
        for view in previewCards {
            view.isHidden = true
            view.clear()
        }
    }

    /// The row view left the table: its text's inline image interest goes, so a view waiting in AppKit's reuse queue
    /// holds none (ES 1.8.5, C78).
    package func leftTable() {
        mountMessageReceipt(nil)
        messageText.suspendInlineImages()
    }

    /// The row view is in the table again: its text asks again for the inline images it released when it left.
    package func joinedTable() {
        messageText.resumeInlineImages()
    }

    /// Tracks the pointer for the hover bar.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer moved inside the row: the timeline decides again what it hovers, which changes only when what the
    /// pointer is over changed (an overlay over the list went away under it).
    package override func mouseMoved(with event: NSEvent) {
        underlineTime(at: event.locationInWindow)
        configuration?.handler?.pointerMoved(in: self, to: event.locationInWindow)
    }

    /// Underlines the time while the pointer at `point` (window coordinates, nil when gone) is on it.
    private func underlineTime(at point: CGPoint?) {
        let local = point.map { convert($0, from: nil) }
        let on = local.map { !timeUnderline.isHidden && timeUnderline.frame.contains($0) } ?? false
        timeUnderline.showUnderline(on)
    }

    /// The part of `line`'s frame its text covers, where the line's alignment puts it.
    static func inkFrame(of line: RowLine) -> NSRect {
        let measured = line.measuredWidth ?? TimelineRowLines.measure(line.text, font: line.font)
        let width = min(ceil(measured), line.frame.width)
        let x = switch line.alignment {
        case .leading: line.frame.minX
        case .center: line.frame.midX - width / 2
        case .trailing: line.frame.maxX - width
        }
        return NSRect(x: x, y: line.frame.minY, width: width, height: line.frame.height)
    }

    /// The pointer entered: the timeline decides what it hovers (the row, or the message of the hover bar over the row's
    /// top), which shows its hover bar, the Add Reaction pill, the hover fill and a continuation's gutter time. Without a
    /// timeline the row takes the hover itself.
    package override func mouseEntered(with event: NSEvent) {
        underlineTime(at: event.locationInWindow)
        guard let handler = configuration?.handler else {
            setHovering(true)
            return
        }
        handler.pointerEntered(self, at: event.locationInWindow)
    }

    /// The pointer left: the timeline decides what it hovers now (another row, the bar of this row, or nothing).
    package override func mouseExited(with event: NSEvent) {
        underlineTime(at: nil)
        guard let handler = configuration?.handler else {
            setHovering(false)
            return
        }
        handler.pointerLeft(self, at: event.locationInWindow)
    }

    /// Whether the message opens its thread or media when an assistive client presses it.
    package var offersMessagePress: Bool {
        configuration?.handler?.canClickMessage(self) == true || pressAction != nil
    }

    /// VoiceOver's press on the message: the Threads tab opens the thread, or a media message opens its viewer.
    package override func accessibilityPerformPress() -> Bool {
        if configuration?.handler?.messageClicked(self) == true {
            return true
        }
        guard let action = pressAction else {
            return false
        }
        TimelineMessageElement.afterAnswering(forCurrentMessage { self.perform(action) })
        return true
    }

    /// Shows or hides the row's hover state: the timeline's hover bar over it, the Add Reaction pill, the fill and the
    /// gutter time.
    package func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else {
            return
        }
        self.hovering = hovering
        if !hovering { openTarget?.showCardFace(.rest) }
        hoverLookChanges += 1
        HoverWork.lookChanges += 1
        // A redraw of this row only: the fill on its layer and the revealed parts of its lines; nothing is laid out.
        needsDisplay = true
        applyReveal()
        pills.showAddPill(hovering)
        configuration?.handler?.hoverChanged(self, hovering: hovering)
    }

    /// A secondary click (a right click, a two-finger tap, a control-click) anywhere on the message but a reaction pill
    /// opens its context menu (`contextMenu(for:)`) as Slack's card at the pointer, the card More opens (H14). A handler that shows no card
    /// (search results, the Pins and Threads tabs) gets the system's menu instead, and the row keeps its hover look while
    /// it is open.
    package override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = contextMenu(for: event) else {
            return nil
        }
        if configuration?.handler?.openContextMenu(menu, of: self, at: event.locationInWindow) == true {
            return nil
        }
        contextGrowth = messageMenuGrowth(of: menu)
        menu.delegate = self
        return menu
    }

    /// The context menu of a secondary click `event`: the message menu's items (`messageMenu`), led by Open Link and Copy
    /// Link Address when the click was on a link (Open Link alone on a pill); none on a reaction pill. An unsent message's is its fix menu
    /// (DESIGN 3.12.3).
    package func contextMenu(for event: NSEvent) -> NSMenu? {
        // A reaction pill opens none: Slack shows only its hover card there.
        guard !pills.hasPill(atWindowPoint: event.locationInWindow), let menu = messageMenu() else {
            return nil
        }
        if fixMenu == nil, !messageText.isHidden, let target = messageText.linkTarget(at: event.locationInWindow) {
            var leading: [NSMenuItem] = []
            let open = NSMenuItem(title: L10n.actionOpenLink(), action: #selector(openLink(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = ContextLink(target: target)
            leading.append(open)
            if case .link(let link) = target {
                let copy = NSMenuItem(title: L10n.actionCopyLinkAddress(), action: #selector(copyLinkAddress(_:)), keyEquivalent: "")
                copy.target = self
                copy.representedObject = link.url.rawValue
                leading.append(copy)
            }
            leading.append(.separator())
            for (index, item) in leading.enumerated() {
                menu.insertItem(item, at: index)
            }
        }
        return menu
    }

    /// Where Copy Link Address writes: the general pasteboard; tests give one of their own.
    package var linkPasteboard = NSPasteboard.general

    /// Open Link from the context menu: the link or pill opens as a click on it does.
    @objc private func openLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? ContextLink else {
            return
        }
        configuration?.handler?.open(link.target, from: self)
    }

    /// Copy Link Address from the context menu.
    @objc private func copyLinkAddress(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else {
            return
        }
        copyAddress(address)
    }

    /// Copies the address chosen from the message's links.
    func copyAddress(_ address: String) {
        linkPasteboard.clearContents()
        linkPasteboard.setString(address, forType: .string)
    }

    /// The message menu (C65): the row's actions in Slack's order, which the context menu and the hover bar's More open,
    /// ending with the message's delivery and who has seen it (`MessageMenuReceipts`); an unsent message's is its fix menu.
    /// The hover bar's More leaves out the actions in `leaving`, which its cells offer, as Slack's More menu does.
    package func messageMenu(leaving: Set<TimelineRowAction> = []) -> NSMenu? {
        guard let configuration else {
            return nil
        }
        if let fixes = fixMenu {
            return fixes
        }
        return rowMenu(for: configuration).menu(leaving: leaving)
    }

    /// The growth of `menu`, this row's message menu (`messageMenu()`): it gains, as its last group, what the room's
    /// rules allow when they are read while it shows (DESIGN.md C65). Nil for an unsent message's fix menu.
    package func messageMenuGrowth(of menu: NSMenu) -> MessageMenuGrowth? {
        guard let configuration, fixMenu == nil else {
            return nil
        }
        return rowMenu(for: configuration).growth(of: menu)
    }

    /// Resolve the live handler weakly so the row never owns its controller through an open menu.
    private func rowMenu(for configuration: TimelineRowConfiguration) -> MessageMenu.Row {
        MessageMenu.Row(item: configuration.item, context: configuration.context) { [weak self] in self?.configuration?.handler }
    }

    /// Whether the row has a message menu: an unsent message's fix menu, or any action on the item. Asked when an
    /// assistive application lists the message's actions, so it builds no menu and reads no receipts.
    package var hasMessageMenu: Bool {
        guard let configuration else {
            return false
        }
        return fixMenu != nil || !TimelineRowAction.available(for: configuration.item, in: configuration.context).isEmpty
    }

    /// Opens the message menu for an assistive application's Show Menu: Slack's card with its top-leading corner at the
    /// message text's leading edge on the row's top, as a secondary click there opens it (`TimelineRowHandling`), so an
    /// assistive application reads its rows (`MenuCardElement`) and nothing runs AppKit's menu tracking.
    package func showMessageMenu() {
        let corner = LayoutMirror(self)(CGRect(x: TimelineRowMetrics.textLeading, y: bounds.minY, width: 0, height: 0))
        _ = configuration?.handler?.openMessageMenu(of: self, at: convert(CGPoint(x: corner.minX, y: corner.minY), to: nil))
    }

    /// A menu item that performs `action` on the row.
    private func menuItem(for action: TimelineRowAction) -> NSMenuItem {
        let title = configuration.map { SendingFixes.title(of: action, on: $0.item) } ?? action.title
        let perform = configuration.map { rowMenu(for: $0).perform }
        return NSMenuItem(title: title) { perform?(action) }
    }

    /// The row's label, built when an assistive application asks; a picture still on its placeholder ends it with
    /// "loading", so VoiceOver tells it from one drawn (which is the image among the row's parts, `pictureElement`).
    package override func accessibilityLabel() -> String? {
        guard let configuration else {
            return nil
        }
        // A message's spoilers are read only once the person revealed every one of them; until then each is heard as
        // hidden, never its words.
        let spoilers: SpoilerSpeech = messageText.isHidden || messageText.hasCoveredSpoiler ? .hidden : .revealed
        let label = TimelineRowDescription(item: configuration.item, context: configuration.context, spoilers: spoilers).label
        guard drawnPicture == .placeholder, let media = visibleMediaBox else {
            return label
        }
        switch media.shown {
        case .failed(let failure): return label + ", " + failure.words
        case .needsLoad(let size): return label + ", " + L10n.a11yPictureNotLoaded(size: size)
        case .picture, .animation, .preview, .placeholder: return label + ", " + L10n.a11yPictureLoading()
        }
    }

    /// The row's help: its shield's full sentence (DESIGN 3.8.3), which VoiceOver reads after a pause or on request;
    /// the label carries only the shield's word, so a run of messages from one sender does not repeat the sentence.
    package override func accessibilityHelp() -> String? {
        configuration.flatMap { TimelineRowDescription.help(of: $0.item) }
    }

    /// Whether a picture message's picture is drawn yet: nil on a row that draws no picture (text, a file, audio, a
    /// video, whose box draws no frame of it).
    private var drawnPicture: DrawnPicture? {
        guard let media = visibleMediaBox, case .media(let item) = configuration?.item.content, item.kind == .image || item.kind == .sticker else {
            return nil
        }
        return media.showsImage ? .drawn(item) : .placeholder
    }

    /// The drawn picture as an image element named by its description (the caption, the sender's description or the
    /// file name: the event's body), the same element on every listing while it shows the same description, since a
    /// client reads an element's attributes after it was listed.
    private func pictureElement(parent: NSView) -> DrawnImageElement? {
        guard case .drawn(let item) = drawnPicture, let configuration, let media = visibleMediaBox else {
            return nil
        }
        let body = item.body.revealForDisplay().trimmingCharacters(in: .whitespacesAndNewlines)
        let label = body.isEmpty ? TimelineText.summary(of: .media(item), context: configuration.context) : body
        if picture?.accessibilityLabel() != label {
            picture = DrawnImageElement(label: label, view: media)
        }
        picture?.setAccessibilityParent(parent)
        return picture
    }

    /// The row's actions as custom actions, and Show Original on a rich reply whose original it leads to (DESIGN.md 3.9).
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let configuration else {
            return nil
        }
        var actions = TimelineRowAction.available(for: configuration.item, in: configuration.context).map { action in
            NSAccessibilityCustomAction(name: SendingFixes.title(of: action, on: configuration.item)) { [weak self] in
                self?.perform(action)
                return true
            }
        }
        actions += pollVoteActions
        if openableQuote != nil {
            actions.append(
                NSAccessibilityCustomAction(name: L10n.actionsShowOriginal()) { [weak self] in
                    self?.showOriginal()
                    return true
                })
        }
        if !messageText.isHidden, messageText.hasCoveredSpoiler {
            actions.append(
                NSAccessibilityCustomAction(name: L10n.a11yRevealSpoiler()) { [weak self] in
                    self?.revealSpoilers()
                    return true
                })
        }
        if let media = visibleMediaBox, media.offersPlay {
            actions.append(
                NSAccessibilityCustomAction(name: media.playbackAction) { [weak self] in
                    self?.visibleMediaBox?.togglePlayback() == true
                })
        }
        if let media = visibleMediaBox, !media.action.isHidden {
            actions.append(
                NSAccessibilityCustomAction(name: media.action.title) { [weak self] in
                    self?.mediaTileAction()
                    return true
                })
        }
        if let sender = TimelineRowHeader.header(of: configuration.item.content)?.sender {
            actions.append(
                NSAccessibilityCustomAction(name: L10n.actionsShowProfile()) { [weak self] in
                    guard let self else { return false }
                    TimelineMessageElement.afterAnswering(forCurrentMessage { self.openSender(sender) })
                    return true
                })
        }
        return actions
    }

    /// The row's links and pills, the gap button and the failure line, each the child of `accessibilityHost`.
    package override func accessibilityChildren() -> [Any]? {
        accessibilityParts(listedBy: accessibilityHost)
    }

    /// The row's parts as `host` lists them to an assistive client, each naming `host` as its parent: the message
    /// element of the cell AppKit presents for the row (`TimelineRowCell`), or the row itself outside a table. The element
    /// that lists the parts names itself, so a part never names another (row K6: a row view that also held a second cell,
    /// one AppKit no longer presented, had every picture name that cell's element, off screen, while the presented one
    /// listed it, and VoiceOver's move up from a picture went there).
    package func accessibilityParts(listedBy host: NSView) -> [Any] {
        var children: [Any] = messageText.isHidden ? [] : messageText.regionElements(parent: host)
        if timeTip.isAccessibilityElement() {
            timeTip.setAccessibilityParent(host)
            children.insert(timeTip, at: 0)
        }
        // The "Not encrypted" mark, drawn after the time on the name row (D11).
        if !notEncryptedTip.isHidden, notEncryptedTip.isAccessibilityElement() {
            notEncryptedTip.setAccessibilityParent(host)
            children.insert(notEncryptedTip, at: timeTip.isAccessibilityElement() ? 1 : 0)
        }
        if let picture = pictureElement(parent: host) {
            children.append(picture)
        }
        var views: [NSView] = []
        if let dateButton = datePill?.menuButton {
            views.append(dateButton)
        }
        views.append(contentsOf: setupButtons.map(\.view))
        // A poll's answers are controls of the message, in reading order before End Poll… (C44).
        let controls = ([gapButton, profileButton] as [NSView?]) + pollButtons + [pollEndButton, inlineActionButton, activityDisclosureButton]
        for button in controls.compactMap({ $0 }) where !button.isHidden {
            views.append(button)
        }
        if let messageReceipt, !messageReceipt.isHidden {
            views.append(messageReceipt)
        }
        if glyphButton?.isHidden == false {
            failureLine.setAccessibilityParent(host)
            children.append(failureLine)
        }
        if !pills.isHidden {
            views.append(contentsOf: pills.buttons)
        }
        for card in previewCards where !card.isHidden {
            card.setAccessibilityParent(host)
            children.append(card)
        }
        if !repliesBar.isHidden {
            views.append(repliesBar)
        }
        if let inlineEditor, !inlineEditor.isHiddenOrHasHiddenAncestor {
            views.append(inlineEditor)
        }
        // A control's element is its cell, which AppKit serves to an assistive application; the control itself reads
        // as an element of unknown role from outside (`VoiceOverGroup.element(of:)`).
        let elements = views.map(VoiceOverGroup.element(of:))
        for element in elements {
            element.setAccessibilityParent(host)
        }
        let parts = children + elements
        guard case .poll(let poll)? = configuration?.item.content, !pollOptionButtons.isEmpty else {
            return parts
        }
        pollAnswersGroup.setAccessibilityRole(poll.maxSelections > 1 ? .group : .radioGroup)
        pollAnswersGroup.setAccessibilityLabel(L10n.a11yPoll(question: poll.question))
        let grouped = pollAnswersGroup.gather(parts)
        pollAnswersGroup.setAccessibilityParent(host)
        return grouped ?? parts
    }

    /// Names the options by their question while preserving each native answer control.
    private lazy var pollAnswersGroup = makePollAnswersGroup()

    /// Looks up the visible controls whenever the row's accessible children are read.
    private func makePollAnswersGroup() -> VoiceOverGroup {
        VoiceOverGroup(role: .radioGroup, label: "", host: self) { [weak self] in self?.pollOptionButtons ?? [] }
    }

    /// What pressing the row's message does for an assistive application: Open on a picture, video, audio or file, as
    /// a double click does; nil on every other row, which has no press.
    package var pressAction: TimelineRowAction? {
        guard let configuration else {
            return nil
        }
        return TimelineRowAction.available(for: configuration.item, in: configuration.context).contains(.open) ? .open : nil
    }

    /// The element Accessibility shows for this row: the message element of the row's cell once the table placed one
    /// (`TimelineRowCell`, which explains why), the row view itself outside a table.
    package var messageElement: TimelineMessageElement? {
        presentedCell?.element ?? subviews.lazy.compactMap { ($0 as? TimelineRowCell)?.element }.first
    }

    /// The cell the table placed in the row last, which is the one AppKit presents: a row view can hold a second, older
    /// cell AppKit no longer presents (seen from outside in row K6), whose element must not become the parts' parent.
    private weak var presentedCell: TimelineRowCell?

    /// The editor of the row's message while it is edited in place: the last of the message's parts, so VoiceOver finds
    /// it where it reads the message, although it floats over the row outside the table (`InlineEditCover`).
    package weak var inlineEditor: NSView?

    /// The parent of the row's parts.
    private var accessibilityHost: NSView {
        messageElement ?? self
    }

    /// The table placed the row's cell: its message element answers from this row.
    package override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let cell = subview as? TimelineRowCell {
            cell.element.row = self
            presentedCell = cell
            cell.element.standIn = nil
            cell.placedIn = self
        }
    }

    /// The table took the row's cell away: its element no longer answers from this row.
    package override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if let cell = subview as? TimelineRowCell, cell.element.row === self {
            cell.element.row = nil
        }
        if subview === presentedCell {
            presentedCell = subviews.last { $0 !== subview && $0 is TimelineRowCell } as? TimelineRowCell
        }
        if let cell = subview as? TimelineRowCell, cell.placedIn === self {
            cell.placedIn = nil
        }
    }

    /// Whether accessibility focus sits on the row.
    package override func isAccessibilityFocused() -> Bool {
        accessibilityFocus == .focused
    }

    /// Records accessibility focus set by an assistive application and tells the controller.
    package override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        accessibilityFocus = accessibilityFocused ? .focused : .unfocused
        guard let configuration else {
            return
        }
        configuration.handler?.accessibilityFocusChanged(configuration.item.id, focus: accessibilityFocus)
    }

    /// Performs one of the row's actions.
    package func perform(_ action: TimelineRowAction) {
        guard let configuration else {
            return
        }
        if action == .explainUnreadable {
            showWhy(configuration)
            return
        }
        configuration.handler?.perform(action, on: configuration.item)
    }

    /// Why? on an unreadable message: the popover over the row's link (over the row when VoiceOver chose it) with the
    /// full sentence and the one fix, which goes to the window as Encryption Settings… does (DESIGN 3.8.3, [C66]).
    private func showWhy(_ configuration: TimelineRowConfiguration) {
        guard let why = UnreadableWhy(configuration.item, context: configuration.context) else {
            return
        }
        let item = configuration.item
        let handler = configuration.handler
        let content = UnreadableWhyController(why) { fix in handler?.perform(fix.action, on: item) }
        shownWhy = content
        guard FormKit.window(of: self) != nil else {
            return
        }
        let card = CardPopover(content: content)
        content.dismiss = { [weak card] in card?.close() }
        card.onClose = { [weak self, weak content] in
            if let self, self.shownWhy === content {
                self.shownWhy = nil
                self.whyCard = nil
            }
        }
        closeWhy()
        whyCard = card
        let anchor: NSView = inlineActionControl.map { $0 as NSView } ?? self
        card.show(relativeTo: anchor.bounds, of: anchor, placement: .below)
    }

    /// Closes the Why? popover, if it shows.
    private func closeWhy() {
        let card = whyCard
        whyCard = nil
        shownWhy = nil
        card?.close()
    }

    /// A row that leaves its window closes its Why? popover.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if FormKit.window(of: self) == nil {
            closeWhy()
        }
    }

    /// The gap row's button and spinner: the spinner spins beside "Loading…" while the gap's history loads (DESIGN 3.8.1).
    private func configureGap(_ configuration: TimelineRowConfiguration) {
        if case .windowEdge(let edge) = configuration.item.content {
            spinner?.stopAnimation(nil)
            let gapButton = makeGapButton()
            LinkButtonPresentation.setTitle(
                TimelineRowLines.edgeButtonTitle(edge), on: gapButton, font: RowLineStyle.summary.font, ink: FabricColor.color(.link), alignment: .center)
            gapButton.isHidden = false
            return
        }
        guard case .gap(let gap) = configuration.item.content else {
            gapButton?.isHidden = true
            spinner?.stopAnimation(nil)
            return
        }
        let context = configuration.context
        let state = TimelineText.gapState(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        if state == .loading, context.deferredLoadingGap != gap.gap {
            let spinner = self.spinner ?? WaitingSpinner()
            if self.spinner == nil {
                spinner.style = .spinning
                spinner.controlSize = .mini
                spinner.isDisplayedWhenStopped = false
                self.spinner = spinner
            }
            spinner.startAnimation(nil)
        } else {
            spinner?.stopAnimation(nil)
        }
        guard TimelineRowLines.gapOffersLoading(gap, context: context) else {
            gapButton?.isHidden = true
            return
        }
        let title = state == .failed ? L10n.timelineJumpTryAgain() : state.words
        let gapButton = makeGapButton()
        LinkButtonPresentation.setTitle(title, on: gapButton, font: RowLineStyle.summary.font, ink: FabricColor.color(.link), alignment: .center)
        gapButton.isHidden = false
    }

    private func makeGapButton() -> KeyStopButton {
        if let gapButton { return gapButton }
        let button = KeyStopButton()
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(loadMissing(_:))
        gapButton = button
        return button
    }

    /// Whether `item` is an echo showing the pending look.
    private static func pendingLook(of item: TimelineItem) -> PendingLook {
        if case .outgoing(let echo) = item.content { echo.pendingLook } else { .notYet }
    }

    /// The pill target naming the account's user, which draws amber (DESIGN C41).
    private static func ownMention(in item: TimelineItem) -> MentionTarget? {
        guard case .message(let message) = item.content else { return nil }
        return TimelineText.ownMention(in: message)
    }

    /// The words of another person's message that the account's keyword rules highlighted, which its body marks. A
    /// media row draws no caption, so it marks none.
    private static func keywords(in item: TimelineItem) -> [String] {
        guard case .message(let message) = item.content, message.header.authorship == .others else {
            return []
        }
        return message.mentionsOfYou.keywords
    }

    /// The gap button was pressed.
    @objc private func loadMissing(_ sender: Any?) {
        perform(.loadMissing)
    }

    /// Places the click targets over the run's sender picture and name (3.13.3): shown only on a run's first row of a
    /// message from a person, over the picture the row draws and over the line that names them.
    private func placeSenderTargets(over drawing: RowDrawing) {
        let sender = configuration.flatMap { TimelineRowHeader.header(of: $0.item.content)?.sender }
        guard let sender else {
            senderPictureTarget.isHidden = true
            senderNameTarget.isHidden = true
            return
        }
        senderPictureTarget.sender = sender
        senderPictureTarget.part = .picture
        if let shown = drawing.avatar, shown.user == sender.rawValue {
            senderPictureTarget.frame = shown.frame
            senderPictureTarget.isHidden = false
        } else {
            senderPictureTarget.isHidden = true
        }
        if let name = drawing.lines.first(where: { $0.style == .sender }), name.frame.width > 0 {
            senderNameTarget.sender = sender
            senderNameTarget.part = .name(font: name.font, colour: name.ink)
            // The target and its underline span the name's words, as Slack's sender button does.
            senderNameTarget.frame = Self.inkFrame(of: name)
            senderNameTarget.isHidden = false
        } else {
            senderNameTarget.isHidden = true
        }
    }

    /// Places the tooltip over the "Not encrypted" mark the row draws, or hides it where none is drawn.
    private func placeNotEncryptedTip(over drawing: RowDrawing) {
        guard let mark = drawing.notEncrypted else {
            notEncryptedTip.isHidden = true
            notEncryptedTip.toolTip = nil
            notEncryptedTip.setAccessibilityElement(false)
            notEncryptedTip.setAccessibilityLabel(nil)
            return
        }
        notEncryptedTip.frame = mark.frame
        notEncryptedTip.toolTip = mark.help
        notEncryptedTip.setAccessibilityLabel(mark.help)
        notEncryptedTip.setAccessibilityElement(true)
        notEncryptedTip.isHidden = false
    }

    /// The tooltip the "Not encrypted" mark shows, nil where the row draws none (tests read it).
    package var notEncryptedToolTip: String? {
        notEncryptedTip.isHidden ? nil : notEncryptedTip.toolTip
    }

    /// Reveal Spoiler (VoiceOver's action, Space on the message the arrows chose): every spoiler of the message's text is
    /// revealed, its words and links read and reachable from then on (the row's label is built when VoiceOver asks).
    package func revealSpoilers() {
        guard !messageText.isHidden, messageText.hasCoveredSpoiler else {
            return
        }
        messageText.revealAllSpoilers()
    }

    /// Opens the sender's profile the same way as activating a mention.
    private func openSender(_ user: UserId) {
        configuration?.handler?.open(.mention(.user(user)), from: self)
    }

    /// Reuse the actual controls on relayout so a resize or unrelated sync preserves focus and pointer tracking.
    private func layoutSetup(_ cards: [IntroSetupCard]) {
        if setupButtons.map(\.step) != cards.map(\.step) || (setupButtons.first?.view is SidebarOutlinedButton) != (cards.first?.compact == true) {
            clearSetup()
            setupButtons = cards.map { card in
                let button = card.makeButton()
                button.target = self
                button.action = #selector(beginSetup(_:))
                return (card.step, button)
            }
        }
        for (button, card) in zip(setupButtons, cards) {
            button.view.frame = card.frame
        }
    }

    private func clearSetup() {
        for button in setupButtons { button.view.removeFromSuperview() }
        setupButtons.removeAll()
    }

    @objc private func beginSetup(_ sender: ActionButtonView) {
        guard let configuration, case .known(let intro) = configuration.context.intro,
            let action = setupButtons.first(where: { $0.view === sender }) else { return }
        configuration.handler?.startSetup(action.step, in: intro.room)
    }

    /// The intro's View Profile was pressed: the person's profile opens as a pill of them opens it (DESIGN C41).
    @objc private func viewProfile(_ sender: Any?) {
        guard let profilePerson else {
            return
        }
        configuration?.handler?.open(.mention(.user(profilePerson)), from: self)
    }

    /// The inline fix was pressed.
    @objc private func inlineFix(_ sender: Any?) {
        guard let configuration, let action = SendingFixes.of(configuration.item)?.inline else {
            return
        }
        perform(action)
    }

    /// The link after a notice's words was pressed.
    @objc private func performInlineAction(_ sender: Any?) {
        guard let inlineAction else {
            return
        }
        perform(inlineAction)
    }

    /// Delete was pressed: the message that never left this Mac goes.
    @objc private func inlineDelete(_ sender: Any?) {
        perform(.deleteUnsent)
    }

    /// The glyph was pressed: the fix menu opens under it.
    @objc private func showFixMenu(_ sender: Any?) {
        guard let menu = fixMenu, let button = sender as? NSButton else {
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 2), in: button)
    }
}

/// Everything a row shows: the item, its text and image, the row context and where its actions go.
package struct TimelineRowConfiguration {
    package let item: TimelineItem
    /// Its lines, once prepared.
    package internal(set) var prepared: PreparedText?
    /// Its measured text height (used while the lines are being prepared).
    package internal(set) var textHeight: Double
    /// A media row's decoded image, once available.
    package let image: CGImage?
    /// History-request state, freshness, names and locale.
    package let context: TimelineRowContext
    /// The people's pictures decoded so far, which the avatars show in place of the default avatar (C28).
    package internal(set) var photos: [PersonPhoto: CGImage]
    /// The link preview cards under a message's text (C42), once they arrived.
    package let previews: [LinkPreviewCard]
    /// The transcript size used for the sender line and preview cards.
    package let previewScale: TranscriptScale
    /// The composing window’s motion setting for changes to a mounted reaction strip.
    package let motion: MotionSetting
    /// The text column's width the row's height was measured at, when the controller measured it: a picture's tile is
    /// fitted to it, so the tile is the height the row recorded whatever width the row is laid out at (the table's width
    /// can differ from the measured one by a scroller's).
    package internal(set) var columnWidth: CGFloat?
    /// The largest box a picture takes, where a smaller one than the transcript's is asked for (Forward…'s card).
    package let mediaBox: CGFloat
    /// The geometry already supplied to the host's table.
    package internal(set) var measurement: TimelineRowMeasurement?
    /// What a picture row's tile shows when no picture is given: the preview, Load, or why not; nil for the placeholder.
    package let tile: MediaTileShown?
    /// Where actions, link activations and focus changes go: the timeline controller, held weakly. The controller owns
    /// the table, the table owns its row views (the shown ones and those waiting in AppKit's reuse queue, which keep
    /// their configuration until they are reused) and each view owns its configuration, so a strong reference here
    /// closed a cycle that kept a closed window's controller alive with the last timeline it showed and that timeline's
    /// listeners (C77, CR-W13-170). Nil once the controller is gone: a row view something else still holds then sends
    /// nothing.
    package weak let handler: (any TimelineRowHandling)?

    /// A configuration from its parts; no person's picture is decoded unless `photos` gives them.
    package init(
        item: TimelineItem, prepared: PreparedText?, textHeight: Double, image: CGImage?, context: TimelineRowContext,
        handler: any TimelineRowHandling, photos: [PersonPhoto: CGImage] = [:], previews: [LinkPreviewCard] = [],
        previewScale: TranscriptScale = .standard, columnWidth: CGFloat? = nil, tile: MediaTileShown? = nil,
        measurement: TimelineRowMeasurement? = nil, motion: MotionSetting = .standard, mediaBox: CGFloat = TimelineRowMetrics.mediaBox
    ) {
        self.mediaBox = mediaBox
        self.previewScale = previewScale
        self.motion = motion
        self.columnWidth = columnWidth
        self.measurement = measurement
        self.tile = tile
        self.item = item
        self.prepared = prepared
        self.textHeight = textHeight
        self.image = image
        self.context = context
        self.handler = handler
        self.photos = photos
        self.previews = previews
    }

    /// `base` with `prepared` lines, `image` and `tile`, sending to `base`'s handler while it lives.
    private init(_ base: TimelineRowConfiguration, prepared: PreparedText?, image: CGImage?, tile: MediaTileShown?, context: TimelineRowContext? = nil) {
        item = base.item
        self.prepared = prepared
        textHeight = base.textHeight
        self.image = image
        self.context = context ?? base.context
        handler = base.handler
        photos = base.photos
        previews = base.previews
        previewScale = base.previewScale
        motion = base.motion
        columnWidth = base.columnWidth
        mediaBox = base.mediaBox
        measurement = base.measurement
        self.tile = tile
    }

    /// The configuration with other prepared lines.
    func with(prepared: PreparedText?) -> TimelineRowConfiguration {
        TimelineRowConfiguration(self, prepared: prepared, image: image, tile: tile)
    }

    /// This configuration in `context`: the same item, text, picture and tile.
    func with(context: TimelineRowContext) -> TimelineRowConfiguration {
        TimelineRowConfiguration(self, prepared: prepared, image: image, tile: tile, context: context)
    }

    /// The configuration with another image.
    func with(image: CGImage?) -> TimelineRowConfiguration {
        TimelineRowConfiguration(self, prepared: prepared, image: image, tile: tile)
    }

    /// The configuration whose picture tile shows `shown`.
    func with(shown: MediaTileShown) -> TimelineRowConfiguration {
        if case .picture(let image) = shown {
            return TimelineRowConfiguration(self, prepared: prepared, image: image, tile: nil)
        }
        return TimelineRowConfiguration(self, prepared: prepared, image: nil, tile: shown)
    }

    /// What the picture tile shows: the picture when there is one, else `tile`, else the placeholder.
    var shownMedia: MediaTileShown {
        image.map(MediaTileShown.picture) ?? tile ?? .placeholder
    }
}

/// Where a row's actions go: the timeline controller, which forwards them to the composer, menus and sheets. Class-bound,
/// so a row's configuration holds it weakly and a row never owns its controller (CR-W13-170).
package protocol TimelineRowHandling: AnyObject {
    /// The timeline shown now (account, room and thread); a menu built in another one does not act.
    var shownTimeline: TimelineKey? { get }
    /// Only message surfaces that can save files offer a download beside the file name.
    var offersDownloads: Bool { get }
    /// The timeline of a message's hover preview, including rows in a multi-room feed.
    func previewTimeline(for row: TimelineRowView) -> TimelineKey?
    func perform(_ action: TimelineRowAction, on item: TimelineItem)
    /// Opens or closes a summary's individual activity events in the timeline.
    func toggleActivityRun(_ id: TimelineRowID)
    /// Starts a step from a new room's introduction.
    func startSetup(_ action: IntroSetup, in room: RoomId)
    /// Opens a link, pill or disclosure of a message.
    func open(_ target: RegionTarget)
    /// Opens the target in the account and conversation of the given row.
    func open(_ target: RegionTarget, from row: TimelineRowView)
    /// Opens the link of one of `item`'s preview cards.
    func openPreview(_ url: PreviewURL, on item: TimelineItem)
    /// Hides one of `item`'s preview cards for good.
    func hidePreview(_ url: PreviewURL, on item: TimelineItem)
    /// Accessibility focus moved onto or off the row of `row`.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus)
    /// An interaction of the row's reactions, replies bar or reply context on `item`, with the control it came from.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?)
    /// The pointer entered or left `row`, or it became or stopped being keyboard-selected: the timeline places its one
    /// hover bar over the row or takes it away (DESIGN.md C51).
    func hoverChanged(_ row: TimelineRowView, hovering: Bool)
    /// Adds the last section of `item`'s More actions menu to `menu` as it opens (owner 2026-11-08): the delivery of the
    /// account's own message and who has seen it, read from the store now.
    func addReceipts(to menu: NSMenu, for item: TimelineItem)
    /// A secondary click at `point` (window coordinates) on `row`: its message menu opens as Slack's card there (C65);
    /// false when the handler shows no card, so the row's menu shows as the system's.
    func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool
    /// A secondary click at `point` (window coordinates) on `row` opens `menu`, its context menu, as Slack's card there;
    /// false when the handler shows no card, so the menu shows as the system's.
    func openContextMenu(_ menu: NSMenu, of row: TimelineRowView, at point: NSPoint) -> Bool
    /// The pointer entered `row` at `point` (window coordinates): the handler decides which row it hovers, as the
    /// timeline's hover bar over the row's top belongs to the row below (DESIGN.md C51).
    func pointerEntered(_ row: TimelineRowView, at point: CGPoint)
    /// The pointer left `row` at `point` (window coordinates).
    func pointerLeft(_ row: TimelineRowView, at point: CGPoint)
    /// The pointer moved to `point` (window coordinates) inside `row`.
    func pointerMoved(in row: TimelineRowView, to point: CGPoint)
    /// The system's context menu of a row opened (`growth` holds it): it gains what the room's rules allow when they
    /// are read while it shows (DESIGN.md C65).
    func messageMenuOpened(_ growth: MessageMenuGrowth)
    func messageMenuClosed(_ growth: MessageMenuGrowth)
    /// Load or Try Again on `item`'s picture tile.
    func retryMedia(of item: TimelineItem)
    /// The hover card of one of the row's parts: shown over `view` once the tooltip delay has passed, or withdrawn (nil).
    func hoverCard(_ content: HoverCardContent?, over view: NSView)
    /// The currently available date divider commands, in menu section order.
    func datePillActions() -> [[DatePillAction]]
    /// Whether a plain click on this message acts. Used when AppKit lists the message's press action.
    func canClickMessage(_ row: TimelineRowView) -> Bool
    /// A plain click on `row`'s message (its words with no drag and no link, pill or picture under it, or the message's
    /// area outside its buttons), or VoiceOver's press on it: answers whether the handler acted. The Threads tab's cards
    /// open the message's thread (DESIGN.md C54); the conversation does nothing, as Slack's does.
    func messageClicked(_ row: TimelineRowView) -> Bool
    /// Whether `item`'s time is a link to the message, as Slack's times are: the Threads tab's cards' times, and the
    /// root's in its own thread card (Slack's "Open in channel").
    func timeIsLink(of item: TimelineItem) -> Bool
    /// A drag selection that started in `row`'s message is at `windowPoint`: the host extends it through the messages
    /// it reaches and answers true, or false while the pointer is still on the message it started in (B-130).
    func dragSelection(from row: TimelineRowView, to windowPoint: NSPoint) -> Bool
    /// A press began a selection in `row`'s message: any selection in the other messages goes.
    func selectionBegan(in row: TimelineRowView)
    func dragSelectionEnded()
    /// Copy while a selection spans messages: the host writes the passage and answers true.
    func copySpanningSelection() -> Bool
    /// The time of `item` was clicked, where it is a link.
    func timeClicked(of item: TimelineItem)
}

/// What a handler that does not take them does with a plain click and a time: nothing, as the conversation does.
extension TimelineRowHandling {
    /// A preview with no live timeline cannot act on a file.
    package var offersDownloads: Bool { shownTimeline != nil }

    /// Aggregate and preview timelines have no room setup.
    package func startSetup(_ action: IntroSetup, in room: RoomId) {}

    package func previewTimeline(for row: TimelineRowView) -> TimelineKey? { shownTimeline }
    package func open(_ target: RegionTarget, from row: TimelineRowView) { open(target) }

    /// Surfaces without a timeline show no expandable activity runs.
    package func toggleActivityRun(_ id: TimelineRowID) {}

    /// A host without transcript navigation has no date actions.
    package func datePillActions() -> [[DatePillAction]] { [] }

    /// A plain click has no action in the conversation.
    package func canClickMessage(_ row: TimelineRowView) -> Bool {
        false
    }

    /// Nothing acts on a plain click.
    package func messageClicked(_ row: TimelineRowView) -> Bool {
        false
    }

    /// A selection stays in the message it started in.
    package func dragSelection(from row: TimelineRowView, to windowPoint: NSPoint) -> Bool {
        false
    }

    /// Nothing to clear.
    package func selectionBegan(in row: TimelineRowView) {}

    /// Nothing to end.
    package func dragSelectionEnded() {}

    /// No selection spans messages.
    package func copySpanningSelection() -> Bool {
        false
    }

    /// Times are no links.
    package func timeIsLink(of item: TimelineItem) -> Bool {
        false
    }

    /// Nothing acts on a time.
    package func timeClicked(of item: TimelineItem) {}
}

nonisolated package enum RowFocus: Sendable, Equatable {
    /// It does.
    case focused
    /// It does not.
    case unfocused
}

/// The link or pill a context menu was opened on, boxed for `representedObject`.
private final class ContextLink: NSObject {
    /// The link or pill.
    let target: RegionTarget

    /// A box of `target`.
    init(target: RegionTarget) {
        self.target = target
    }
}

/// The row keeps its hover look while its context menu is open, as Slack's message does under its menu.
extension TimelineRowView: NSMenuDelegate {
    /// The menu opened over the row.
    package func menuWillOpen(_ menu: NSMenu) {
        setHovering(true)
        if let contextGrowth, contextGrowth.menu === menu {
            configuration?.handler?.messageMenuOpened(contextGrowth)
        }
    }

    /// The menu closed.
    package func menuDidClose(_ menu: NSMenu) {
        setHovering(false)
        if let contextGrowth, contextGrowth.menu === menu {
            configuration?.handler?.messageMenuClosed(contextGrowth)
            self.contextGrowth = nil
        }
    }
}

/// Whether a picture message's picture is drawn yet.
private enum DrawnPicture: Equatable {
    /// The placeholder shows: the picture has not arrived.
    case placeholder
    case drawn(MediaItem)
}

/// The time's Slack tooltip, which its target, passing clicks to the row, leaves to the row.
extension TimelineRowView: DrawnTooltips {
    /// The time's target and tooltip while `point` (window coordinates) is on the time.
    package func drawnTooltip(at point: CGPoint) -> (NSView, SlackTooltip)? {
        let local = convert(point, from: nil)
        if !editedTip.isHidden, editedTip.frame.contains(local), let tip = editedTooltip {
            return (editedTip, tip)
        }
        guard !timeTip.isHidden, timeTip.frame.contains(local), let tip = timestampTooltip else {
            return nil
        }
        return (timeTip, tip)
    }

    /// Localising the full date and time is only necessary for a hover or an accessibility
    /// request. Cache it for the lifetime of this configuration, including pointer moves.
    private var timestampTooltip: SlackTooltip? {
        if let cachedTimeTooltip { return cachedTimeTooltip }
        guard let configuration, let header = TimelineRowHeader.header(of: configuration.item.content) else { return nil }
        let context = configuration.context
        let tooltip = SlackTooltip(
            ThreadTimeLabel.tooltip(of: header.timestamp, day: header.day, today: context.today, locale: context.locale),
            placement: .above, delay: MotionToken.timeTooltipDelay.seconds)
        cachedTimeTooltip = tooltip
        return tooltip
    }

    /// Slack's tooltip over "(edited)": the edit's day and time to the minute, after the time tooltip's wait.
    private var editedTooltip: SlackTooltip? {
        if let cachedEditTooltip { return cachedEditTooltip }
        guard let configuration, let header = TimelineRowHeader.header(of: configuration.item.content), header.edit == .edited,
            let at = header.editedAt
        else {
            return nil
        }
        let context = configuration.context
        let tooltip = SlackTooltip(
            ThreadTimeLabel.tooltip(of: at, day: header.editedDay, today: context.today, locale: context.locale, seconds: false),
            placement: .above, delay: MotionToken.timeTooltipDelay.seconds)
        cachedEditTooltip = tooltip
        return tooltip
    }

    /// Lays the tooltip's place over the drawn "(edited)", hidden when the row draws none.
    func placeEditedTip() {
        guard !messageText.isHidden, let mark = messageText.metaFrames.last, let configuration,
            let header = TimelineRowHeader.header(of: configuration.item.content), header.edit == .edited, header.editedAt != nil
        else {
            editedTip.isHidden = true
            return
        }
        editedTip.frame = messageText.convert(mark, to: self)
        editedTip.isHidden = false
    }
}
