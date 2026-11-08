package import AppKit
package import FabricPresentation
internal import FabricMedia
internal import FabricStore
internal import FabricSync
package import FabricTextLayout
internal import FabricStrings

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
    /// A rich reply's context in the name row.
    let replyContext = ReplyContextView()
    /// A rich reply's quote under the name row.
    let replyQuote = ReplyQuoteView()
    /// The reaction pills.
    let pills = ReactionPillsView()
    /// The replies bar under a thread root.
    let repliesBar = RepliesBarView()
    /// Whether the pointer is over the row (the Add Reaction pill shows while it is).
    package private(set) var hovering = false
    /// Where the pointer last left the row, in window coordinates (the timeline keeps its hover bar when the pointer
    /// moved onto it).
    package private(set) var exitPoint: CGPoint?
    /// The configuration shown.
    private(set) var configuration: TimelineRowConfiguration?
    /// Whether accessibility focus sits on this row.
    private var accessibilityFocus = RowFocus.unfocused
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Whether the table holds keyboard focus, which decides whether the selected row shows a focus ring.
    package var tableKeyboardFocus = RowFocus.unfocused {
        didSet { needsDisplay = true }
    }
    /// The jump flash of a search result opened at this row (3.6.5), if it is that row.
    package private(set) var jumpFlash: JumpFlashPhase?
    /// The flash's tint behind the row's content: a view of its own, which the table's handling of the row's own
    /// background never touches.
    private let jumpTint = NSView()
    /// The flash's 3 pt bar on the row's leading edge.
    private let jumpBar = NSView()

    /// The tint the jump flash draws now (tests and diagnostics): none without a flash.
    package var jumpTintColour: CGColor? {
        jumpTint.isHidden ? nil : jumpTint.layer?.backgroundColor
    }
    /// Whether the flash's bar shows (tests and diagnostics).
    package var showsJumpBar: Bool {
        !jumpBar.isHidden
    }

    /// An empty row; `configure` fills it.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for view in [lines, messageText, media, gapButton, spinner, replyContext, replyQuote, pills, repliesBar] as [NSView] {
            addSubview(view)
        }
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
        repliesBar.onActivate = { [weak self] in
            self?.interact(.openThread, anchor: self?.repliesBar)
        }
        replyContext.onActivate = { [weak self] in
            self?.showOriginal()
        }
        replyQuote.onActivate = { [weak self] in
            self?.showOriginal()
        }
        gapButton.bezelStyle = .push
        gapButton.target = self
        gapButton.action = #selector(loadMissing(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        messageText.onActivate = { [weak self] target in
            self?.configuration?.handler?.open(target)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        jumpTint.wantsLayer = true
        jumpBar.wantsLayer = true
        jumpTint.isHidden = true
        jumpBar.isHidden = true
        addSubview(jumpTint, positioned: .below, relativeTo: lines)
        addSubview(jumpBar)
    }

    /// Shows the jump flash in `phase` (nil: none), the matched words on `searchMatchFill`: a phase change after the
    /// first fades over `quick`, at once under Reduce Motion.
    package func showJump(_ phase: JumpFlashPhase?, marks: [String], options: DisplayOptions) {
        messageText.matches = phase == nil ? [] : marks
        guard phase != jumpFlash else {
            return
        }
        let fades = jumpFlash != nil && phase != nil && options.motion != .reduced
        jumpFlash = phase
        CATransaction.begin()
        CATransaction.setDisableActions(!fades)
        CATransaction.setAnimationDuration(MotionToken.quick.seconds)
        applyJump()
        CATransaction.commit()
    }

    /// The flash's tint and bar for the phase, in the row's appearance: the tint at full strength with the bar while
    /// flashing, at its resting share without the bar after.
    private func applyJump() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint = FabricColor.color(.jumpFlashTint)
            switch jumpFlash {
            case .flashing:
                jumpTint.layer?.backgroundColor = tint.cgColor
            case .resting:
                jumpTint.layer?.backgroundColor = tint.withAlphaComponent(tint.alphaComponent * FabricMotion.jumpFlashRestingShare).cgColor
            case .waiting, nil:
                jumpTint.layer?.backgroundColor = nil
            }
            jumpBar.layer?.backgroundColor = FabricColor.color(.jumpFlashBar).cgColor
        }
        jumpTint.isHidden = jumpFlash == nil || jumpFlash == .waiting
        jumpBar.isHidden = jumpFlash != .flashing
        jumpTint.frame = bounds
        jumpBar.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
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

    /// Shows `configuration`, replacing whatever the row showed.
    package func configure(_ configuration: TimelineRowConfiguration) {
        self.configuration = configuration
        let kind = TimelineRowMetrics.kind(of: configuration.item)
        identifier = kind.reuseIdentifier
        messageText.isHidden = kind != .message && kind != .echo
        messageText.show(configuration.prepared)
        if case .media(let box) = kind {
            media.isHidden = false
            media.show(box: box, image: configuration.image)
        } else {
            media.isHidden = true
        }
        configureGap(configuration)
        configureInteractions(configuration)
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
        lines.show(TimelineRowLines.lines(for: item, width: width, height: bounds.height, context: configuration.context))
        let kind = TimelineRowMetrics.kind(of: item)
        // A one-line row's line stands where a message's name row does: the context follows it, the quote and the
        // lines under the body follow it.
        let nameTop = kind == .compact ? TimelineRowMetrics.compactLineTop : TimelineRowMetrics.verticalPadding
        let quote = RowInteractionsLayout.quoteHeight(of: item.content.reply)
        let contentTop = nameTop + TimelineRowMetrics.headerHeight + quote
        let textHeight = kind == .compact ? 0 : CGFloat(configuration.prepared?.size.height ?? configuration.textHeight)
        messageText.frame = NSRect(x: TimelineRowMetrics.leadingInset, y: contentTop, width: textWidth, height: textHeight)
        var bodyBottom = contentTop + textHeight
        if case .media(let box) = kind {
            media.frame = NSRect(x: TimelineRowMetrics.leadingInset, y: contentTop, width: CGFloat(box.width), height: CGFloat(box.height))
            bodyBottom = contentTop + CGFloat(box.height)
        }
        layoutInteractions(nameTop: nameTop, bodyBottom: bodyBottom, textWidth: textWidth, configuration: configuration)
        let buttonSize = gapButton.fittingSize
        gapButton.frame = NSRect(
            x: (width - buttonSize.width) / 2, y: (bounds.height - buttonSize.height) / 2, width: buttonSize.width, height: buttonSize.height)
        spinner.frame = NSRect(x: gapButton.frame.maxX + 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        jumpTint.frame = bounds
        jumpBar.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
    }

    /// Shows the keyboard focus ring and the selection as a layer background.
    package override func updateLayer() {
        let focused = isSelected && tableKeyboardFocus == .focused
        var fill = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if focused {
                fill = LegacyStyle.focusedRowFill.cgColor
            } else if hovering, HoverBarCells.offersBar(configuration?.item) {
                fill = FabricColor.color(.rowHover).cgColor
            }
        }
        layer?.backgroundColor = fill
        layer?.borderWidth = focused ? 2 : 0
        layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
    }

    /// The selection is drawn by `updateLayer`.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// Redraws the focus state when selection changes; a keyboard-selected message shows the hover bar (C51).
    package override var isSelected: Bool {
        didSet {
            needsDisplay = true
            if isSelected != oldValue, tableKeyboardFocus == .focused {
                configuration?.handler?.hoverChanged(self, hovering: isSelected)
            }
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
        hovering = false
        repliesBar.setHovered(false)
        jumpFlash = nil
        messageText.matches = []
        jumpTint.isHidden = true
        jumpBar.isHidden = true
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

    /// The pointer entered: the timeline shows its hover bar over the row and the Add Reaction pill shows.
    package override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    /// The pointer left: the hover bar and the Add Reaction pill go.
    package override func mouseExited(with event: NSEvent) {
        exitPoint = event.locationInWindow
        setHovering(false)
        exitPoint = nil
    }

    /// Shows or hides the row's hover state: the timeline's hover bar over it and the Add Reaction pill.
    package func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else {
            return
        }
        self.hovering = hovering
        needsDisplay = true
        pills.showAddPill(hovering)
        configuration?.handler?.hoverChanged(self, hovering: hovering)
    }

    /// The row's actions as a context menu.
    package override func menu(for event: NSEvent) -> NSMenu? {
        messageMenu()
    }

    /// The message menu (C65): the row's actions in Slack's order, which the context menu and the hover bar's More open.
    package func messageMenu() -> NSMenu? {
        guard let configuration else {
            return nil
        }
        let actions = TimelineRowAction.available(
            for: configuration.item, capabilities: configuration.context.capabilities, room: configuration.context.room, thread: configuration.context.thread)
        return MessageMenu.menu(of: actions, target: self, selector: #selector(menuAction(_:))) { TimelineMenuAction(action: $0) }
    }

    /// The row's label, built when an assistive application asks.
    package override func accessibilityLabel() -> String? {
        guard let configuration else {
            return nil
        }
        return TimelineRowDescription(item: configuration.item, context: configuration.context).label
    }

    /// The row's actions as custom actions, and Show Original on a rich reply whose original it leads to (DESIGN.md 3.9).
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let configuration else {
            return nil
        }
        var actions = TimelineRowAction.available(for: configuration.item, capabilities: configuration.context.capabilities, room: configuration.context.room, thread: configuration.context.thread).map { action in
            NSAccessibilityCustomAction(name: action.title) { [weak self] in
                self?.perform(action)
                return true
            }
        }
        if openableQuote != nil {
            actions.append(
                NSAccessibilityCustomAction(name: L10n.actionsShowOriginal()) { [weak self] in
                    self?.showOriginal()
                    return true
                })
        }
        return actions
    }

    /// The row's links and pills, and the gap button.
    package override func accessibilityChildren() -> [Any]? {
        var children: [Any] = messageText.isHidden ? [] : messageText.regionElements(parent: self)
        if !gapButton.isHidden {
            children.append(gapButton)
        }
        if !pills.isHidden {
            children.append(contentsOf: pills.buttons)
        }
        if !repliesBar.isHidden {
            children.append(repliesBar)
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
        let activity = context.activity(of: gap.gap)
        switch (activity, context.freshness, gap.fill) {
        case (.loading(let loading), _, _) where loading == gap.gap:
            gapButton.isHidden = true
            spinner.startAnimation(nil)
        case (_, .offline, _), (_, _, .unavailable):
            gapButton.isHidden = true
            spinner.stopAnimation(nil)
        default:
            gapButton.isHidden = false
            gapButton.title = TimelineText.gapSummary(gap, activity: activity, freshness: context.freshness)
            gapButton.setAccessibilityLabel(gapButton.title)
            spinner.stopAnimation(nil)
        }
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
    /// An interaction of the row's reactions, replies bar or reply context on `item`, with the control it came from.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?)
    /// The pointer entered or left `row`, or it became or stopped being keyboard-selected: the timeline places its one
    /// hover bar over the row or takes it away (DESIGN.md C51).
    func hoverChanged(_ row: TimelineRowView, hovering: Bool)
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
