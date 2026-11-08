package import AppKit
package import FabricPresentation
internal import FabricMedia
internal import FabricRichText
internal import FabricStore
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
package final class TimelineRowView: NSTableRowView {
    /// The texts other than the message's own.
    private let lines = RowTextView()
    /// The message's text.
    private let messageText = MessageTextView()
    /// A media row's box.
    private let media = MediaBoxView()
    /// The gap row's button.
    private let gapButton = NSButton()
    /// The gap row's progress.
    private let spinner = NSProgressIndicator()
    /// The pointer actions shown while the pointer is over the row.
    private let hoverBar = TimelineHoverBar()
    /// The avatar of a run's first row.
    private let avatar = AvatarView(side: TimelineRowMetrics.avatarSide, surface: .card)
    /// The conversation intro's avatar.
    private let introAvatar = AvatarView(side: TimelineRowMetrics.introAvatarSide, surface: .card)
    /// Whether the pointer is over the row, which draws `rowHover` and the gutter time (DESIGN C40).
    private var hovered = RowReveal.resting
    /// The configuration shown.
    private var configuration: TimelineRowConfiguration?
    /// Whether accessibility focus sits on this row.
    private var accessibilityFocus = RowFocus.unfocused
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Whether the table holds keyboard focus, which decides whether the selected row shows a focus ring.
    package var tableKeyboardFocus = RowFocus.unfocused {
        didSet { needsDisplay = true }
    }

    /// An empty row; `configure` fills it.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for view in [lines, avatar, introAvatar, messageText, media, gapButton, spinner, hoverBar] as [NSView] {
            addSubview(view)
        }
        gapButton.isBordered = false
        gapButton.title = ""
        avatar.isHidden = true
        gapButton.target = self
        gapButton.action = #selector(loadMissing(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        hoverBar.isHidden = true
        hoverBar.onAction = { [weak self] action in
            self?.perform(action)
        }
        messageText.onActivate = { [weak self] target in
            self?.configuration?.handler?.open(target)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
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

    /// The item shown.
    package var item: TimelineItem? {
        configuration?.item
    }

    /// The message text view (tests and the controller's preparation pass).
    package var textView: MessageTextView {
        messageText
    }

    /// The short texts drawn (tests read them back).
    package var drawnLines: [RowLine] {
        lines.shownLines
    }

    /// The gap row's button title, when it shows one.
    package var gapButtonTitle: String? {
        gapButton.isHidden ? nil : gapButton.title
    }

    /// The marks drawn (tests read them back).
    package var drawnMarks: [RowMark] {
        lines.shownMarks
    }

    /// Whether the row shows an avatar (tests read it).
    package var showsAvatar: Bool {
        !avatar.isHidden
    }

    /// Shows `configuration`, replacing whatever the row showed.
    package func configure(_ configuration: TimelineRowConfiguration) {
        self.configuration = configuration
        let kind = TimelineRowMetrics.kind(of: configuration.item)
        identifier = kind.reuseIdentifier
        messageText.isHidden = kind != .message && kind != .echo
        messageText.ownMention = Self.ownMention(in: configuration.item)
        messageText.show(configuration.prepared)
        if case .media(let box) = kind {
            media.isHidden = false
            media.show(box: box, image: configuration.image)
        } else {
            media.isHidden = true
        }
        configureGap(configuration)
        hoverBar.show(TimelineRowAction.available(for: configuration.item, capabilities: configuration.context.capabilities, room: configuration.context.room, thread: configuration.context.thread).filter(TimelineHoverBar.offered.contains))
        needsLayout = true
        needsDisplay = true
    }

    /// Assigns prepared lines that arrived after the row was configured.
    package func showPrepared(_ text: PreparedText?) {
        guard let configuration else {
            return
        }
        self.configuration = configuration.with(prepared: text)
        messageText.show(text)
    }

    /// Assigns a decoded image that arrived after the row was configured.
    package func showImage(_ image: CGImage?) {
        guard let configuration else {
            return
        }
        self.configuration = configuration.with(image: image)
        if case .media(let box) = TimelineRowMetrics.kind(of: configuration.item) {
            media.show(box: box, image: image)
        }
    }

    /// Frames the subviews by hand from the row metrics.
    package override func layout() {
        super.layout()
        guard let configuration else {
            return
        }
        let width = bounds.width
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        let item = configuration.item
        lines.frame = bounds
        let reveal: RowReveal = isSelected ? .revealed : hovered
        let drawing = TimelineRowLines.drawing(for: item, width: width, height: bounds.height, context: configuration.context, reveal: reveal)
        lines.show(drawing.lines, marks: drawing.marks)
        if let shown = drawing.avatar {
            avatar.isHidden = false
            avatar.show(.personMonogram(userID: shown.user, name: shown.name))
            avatar.frame = shown.frame
        } else {
            avatar.isHidden = true
        }
        if let shown = drawing.introAvatar {
            introAvatar.isHidden = false
            introAvatar.show(shown.content)
            introAvatar.frame = shown.frame
        } else {
            introAvatar.isHidden = true
        }
        let textHeight = CGFloat(configuration.prepared?.size.height ?? configuration.textHeight)
        messageText.frame = NSRect(x: TimelineRowMetrics.textLeading, y: TimelineRowMetrics.contentTop(of: item), width: textWidth, height: textHeight)
        if case .media(let box) = TimelineRowMetrics.kind(of: item) {
            media.frame = TimelineRowLines.mediaFrame(of: item, box: TimelineRowMetrics.fitted(box))
        }
        if case .gap(let gap) = item.content {
            let text = TimelineText.gapSummary(gap, activity: configuration.context.activity(of: gap.gap), freshness: configuration.context.freshness)
            gapButton.frame = TimelineRowLines.gapPill(for: text, width: width, height: bounds.height)
        }
        spinner.frame = NSRect(x: (width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let barSize = hoverBar.fittingSize
        hoverBar.frame = NSRect(x: width - barSize.width - 16, y: 2, width: barSize.width, height: barSize.height)
    }

    /// Draws hover and selection as `rowHover` across the row, and the keyboard focus ring (DESIGN C40).
    package override func updateLayer() {
        let focused = isSelected && tableKeyboardFocus == .focused
        let highlighted = (hovered == .revealed && rowTakesHover) || isSelected
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = highlighted ? FabricColor.color(.rowHover).cgColor : NSColor.clear.cgColor
            layer?.borderColor = FabricColor.color(.focusRing).cgColor
        }
        layer?.borderWidth = focused ? 2 : 0
    }

    /// Whether hover draws on this row: message rows only, never dividers, the New line, gaps or system rows (C51).
    private var rowTakesHover: Bool {
        guard let item = configuration?.item else {
            return false
        }
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .echo, .media, .file, .notice: return true
        case .compact, .intro, .gap, .daySeparator, .readMarker: return false
        }
    }

    /// The selection is drawn by `updateLayer`.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// Redraws the focus state and the gutter time when selection changes.
    package override var isSelected: Bool {
        didSet {
            needsDisplay = true
            needsLayout = true
        }
    }

    /// Forgets the item, its lines and its image before the row is reused for another item (ES 1.8.5); the media
    /// interest itself follows the viewport in `TimelineMediaInterest`, not the row, while the text's inline images are
    /// released here with the text.
    package override func prepareForReuse() {
        super.prepareForReuse()
        configuration = nil
        messageText.show(nil)
        media.show(box: nil, image: nil)
        accessibilityFocus = .unfocused
        hoverBar.isHidden = true
        hovered = .resting
        avatar.isHidden = true
        introAvatar.isHidden = true
    }

    /// The row view left the table: its text's inline image interest goes, so a view waiting in AppKit's reuse queue
    /// holds none (ES 1.8.5, C78).
    package func leftTable() {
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
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Shows the hover bar, the hover fill and a continuation's gutter time.
    package override func mouseEntered(with event: NSEvent) {
        hoverBar.isHidden = hoverBar.isEmpty
        setHovered(.revealed)
    }

    /// Hides the hover bar, the fill and the gutter time.
    package override func mouseExited(with event: NSEvent) {
        hoverBar.isHidden = true
        setHovered(.resting)
    }

    /// Records whether the pointer is over the row and redraws what it reveals.
    package func setHovered(_ reveal: RowReveal) {
        guard reveal != hovered else {
            return
        }
        hovered = reveal
        needsDisplay = true
        needsLayout = true
    }

    /// The row's actions as a context menu.
    package override func menu(for event: NSEvent) -> NSMenu? {
        guard let configuration else {
            return nil
        }
        let menu = NSMenu()
        for action in TimelineRowAction.available(for: configuration.item, capabilities: configuration.context.capabilities, room: configuration.context.room, thread: configuration.context.thread) {
            let entry = NSMenuItem(title: action.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = TimelineMenuAction(action: action)
            menu.addItem(entry)
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// The row's label, built when an assistive application asks.
    package override func accessibilityLabel() -> String? {
        guard let configuration else {
            return nil
        }
        return TimelineRowDescription(item: configuration.item, context: configuration.context).label
    }

    /// The row's actions as custom actions.
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let configuration else {
            return nil
        }
        return TimelineRowAction.available(for: configuration.item, capabilities: configuration.context.capabilities, room: configuration.context.room, thread: configuration.context.thread).map { action in
            NSAccessibilityCustomAction(name: action.title) { [weak self] in
                self?.perform(action)
                return true
            }
        }
    }

    /// The row's links and pills, and the gap button.
    package override func accessibilityChildren() -> [Any]? {
        var children: [Any] = messageText.isHidden ? [] : messageText.regionElements(parent: self)
        if !gapButton.isHidden {
            children.append(gapButton)
        }
        if !hoverBar.isHidden {
            children.append(contentsOf: hoverBar.buttons)
        }
        return children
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
        configuration.handler?.perform(action, on: configuration.item)
    }

    /// The gap row's button and spinner.
    private func configureGap(_ configuration: TimelineRowConfiguration) {
        guard case .gap(let gap) = configuration.item.content else {
            gapButton.isHidden = true
            spinner.stopAnimation(nil)
            return
        }
        let context = configuration.context
        spinner.stopAnimation(nil)
        guard TimelineRowLines.gapOffersLoading(gap, context: context) else {
            gapButton.isHidden = true
            return
        }
        let title = TimelineText.gapSummary(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        gapButton.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: RowLineStyle.summary.font, .foregroundColor: FabricColor.color(.link), .paragraphStyle: paragraph])
        gapButton.isHidden = false
    }

    /// The pill target naming the account's user on another person's message, which draws amber (DESIGN C41).
    private static func ownMention(in item: TimelineItem) -> MentionTarget? {
        guard case .message(let message) = item.content, message.header.authorship == .others, case .naming(let user) = message.mentionsOfYou.pills else {
            return nil
        }
        return .user(user)
    }

    /// The gap button was pressed.
    @objc private func loadMissing(_ sender: Any?) {
        perform(.loadMissing)
    }

    /// A context-menu entry was chosen.
    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let chosen = sender.representedObject as? TimelineMenuAction else {
            return
        }
        perform(chosen.action)
    }
}

/// Everything a row shows: the item, its text and image, the row context and where its actions go.
package struct TimelineRowConfiguration {
    /// The item.
    package let item: TimelineItem
    /// Its lines, once prepared.
    package let prepared: PreparedText?
    /// Its measured text height (used while the lines are being prepared).
    package let textHeight: Double
    /// A media row's decoded image, once available.
    package let image: CGImage?
    /// History-request state, freshness, names and locale.
    package let context: TimelineRowContext
    /// Where actions, link activations and focus changes go: the timeline controller, held weakly. The controller owns
    /// the table, the table owns its row views (the shown ones and those waiting in AppKit's reuse queue, which keep
    /// their configuration until they are reused) and each view owns its configuration, so a strong reference here
    /// closed a cycle that kept a closed window's controller alive with the last timeline it showed and that timeline's
    /// listeners (C77, CR-W13-170). Nil once the controller is gone: a row view something else still holds then sends
    /// nothing.
    package weak let handler: (any TimelineRowHandling)?

    /// A configuration from its parts.
    package init(
        item: TimelineItem, prepared: PreparedText?, textHeight: Double, image: CGImage?, context: TimelineRowContext,
        handler: any TimelineRowHandling
    ) {
        self.item = item
        self.prepared = prepared
        self.textHeight = textHeight
        self.image = image
        self.context = context
        self.handler = handler
    }

    /// `base` with `prepared` lines and `image`, sending to `base`'s handler while it lives.
    private init(_ base: TimelineRowConfiguration, prepared: PreparedText?, image: CGImage?) {
        item = base.item
        self.prepared = prepared
        textHeight = base.textHeight
        self.image = image
        context = base.context
        handler = base.handler
    }

    /// The configuration with other prepared lines.
    func with(prepared: PreparedText?) -> TimelineRowConfiguration {
        TimelineRowConfiguration(self, prepared: prepared, image: image)
    }

    /// The configuration with another image.
    func with(image: CGImage?) -> TimelineRowConfiguration {
        TimelineRowConfiguration(self, prepared: prepared, image: image)
    }
}

/// Where a row's actions go: the timeline controller, which forwards them to the composer, menus and sheets. Class-bound,
/// so a row's configuration holds it weakly and a row never owns its controller (CR-W13-170).
package protocol TimelineRowHandling: AnyObject {
    /// Performs `action` on `item`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem)
    /// Opens a link, pill or disclosure of a message.
    func open(_ target: RegionTarget)
    /// Accessibility focus moved onto or off the row of `row`.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus)
}

/// Whether a row holds focus.
nonisolated package enum RowFocus: Sendable, Equatable {
    /// It does.
    case focused
    /// It does not.
    case unfocused
}

/// A context-menu entry's action, boxed for `representedObject`.
private final class TimelineMenuAction: NSObject {
    /// The action.
    let action: TimelineRowAction

    /// A box of `action`.
    init(action: TimelineRowAction) {
        self.action = action
    }
}
