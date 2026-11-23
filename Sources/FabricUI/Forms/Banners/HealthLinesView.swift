package import AppKit
package import FabricComponents
package import FabricPresentation

/// The footer lines of the list pane [C36] (DESIGN.md 3.20.2): tier-1 and tier-2 facts at the foot of the pane, read
/// as its last rows. A pinned line (one that needs the person now, then a running sync's share) always shows whole, first;
/// the other lines take the rows left of `rowLimit`, highest-ranked on top, and those that do not fit stand as "N more…"
/// (`HealthLine.footerRows(_:limit:)`), which opens Fabric's own drawn card listing every line (`HealthDetailSurface`, never the system's popover). The lowest
/// row's bottom is 8 pt above the pane's bottom edge. Lines are content on the pane: list roles only, never glass,
/// never red.
///
/// ```swift
/// let footer = HealthLinesView(actions: appActions)
/// footer.show([HealthLine.of(.offline, wording: wording)])
/// ```
package final class HealthLinesView: NSView {
    /// The lines, highest-ranked first.
    package private(set) var lines: [HealthLine] = []
    /// The rows drawn, top to bottom (a line's row, or the "N more…" row).
    package private(set) var rows: [HealthLineRowView] = []
    /// Where the buttons lead.
    private let actions: any BannerActions
    /// The display options the waiting spinners follow (Reduce Motion rests them, 3.20.7).
    private let options: DisplayOptionsSource
    /// Called when the footer's height changed.
    package var heightChanged: () -> Void = {}
    /// Called once AppKit changed where the footer is drawn: its frame, or whether it or a view holding it is hidden.
    /// What sits against the footer's top (the ring mirror, 3.25.3) follows this, where the footer is, rather than the
    /// height it asked for, which AppKit applies on its own pass, and the hidden state it applies with it.
    package var placementChanged: () -> Void = {}
    /// Called with the fact of a dismissible line whose close ✕ (or VoiceOver's Dismiss) was pressed.
    package var dismissed: (HealthBanner) -> Void = { _ in }
    /// The drawn card of every line or of a line's whole sentence, while it shows.
    package private(set) var detail: HealthDetailSurface?

    /// The most rows the footer draws.
    package static let maximumRows = 2
    /// The space under the lowest row.
    package static let bottomInset = HealthLineMetrics.footerBottom

    /// An empty footer whose buttons act through `actions` and whose spinners follow `options`.
    package init(actions: any BannerActions, options: DisplayOptionsSource = .shared) {
        self.actions = actions
        self.options = options
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: 0))
        setAccessibilityElement(false)
    }

    /// Footers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The footer is no element of its own, whatever its slot under the list pane sets on it: its rows are, each a
    /// group, and an empty footer reads nothing.
    override package func isAccessibilityElement() -> Bool {
        false
    }

    /// How many rows the footer may take: `maximumRows` in a tall window; one notice and "N more…" in a shorter one,
    /// where two notices of up to three lines each would leave the list only a few rows (`rowLimit(forListHeight:)`).
    /// Pinned lines show whatever the limit (`HealthLine.footerRows(_:limit:)`).
    package var rowLimit = HealthLinesView.maximumRows {
        didSet {
            guard rowLimit != oldValue else {
                return
            }
            showAgain()
        }
    }

    /// The footer's row limit for a list pane `height` tall: two notices from `HealthLineMetrics.wholeNoticesListHeight`,
    /// one and "N more…" below it.
    package static func rowLimit(forListHeight height: CGFloat) -> Int {
        height >= HealthLineMetrics.wholeNoticesListHeight ? maximumRows : 1
    }

    /// Shows the same lines again, under a new row limit.
    private func showAgain() {
        let current = lines
        lines = []
        show(current)
    }

    /// Shows `lines`, highest-ranked first; the same lines change nothing.
    package func show(_ lines: [HealthLine]) {
        guard lines != self.lines else {
            return
        }
        self.lines = lines
        closeDetail()
        rows.forEach { $0.removeFromSuperview() }
        let actions = actions
        let dismiss = dismissal
        let fitted = HealthLine.footerRows(lines, limit: rowLimit)
        rows = fitted.shown.map {
            HealthLineRowView(line: $0, palette: .listPane, options: options, dismiss: dismiss) { action in Self.perform(action, actions: actions) }
        }
        if fitted.folded > 0 {
            rows.append(HealthLineRowView(moreCount: fitted.folded) { [weak self] row in self?.showAll(from: row) })
        }
        for row in rows {
            row.detailsAnchor = { [weak self] row, text in self?.showDetails(text, from: row) }
            addSubview(row)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        reportedHeight = contentHeight
        heightChanged()
    }

    /// The footer's height at its width: its rows and the 8 pt under them, or nothing.
    package var contentHeight: CGFloat {
        contentHeight(forWidth: bounds.width)
    }

    /// The footer's height in a pane `width` wide.
    package func contentHeight(forWidth width: CGFloat) -> CGFloat {
        rows.isEmpty ? 0 : rows.map { $0.rowHeight(forWidth: width) }.reduce(0, +) + Self.bottomInset
    }

    /// The height last reported, so a width that changes a row's form reports once.
    private var reportedHeight: CGFloat = 0

    /// The footer's height for Auto Layout.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }

    /// The frame's size changed: reported to `placementChanged` once applied.
    override package func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if old != newSize {
            placementChanged()
        }
    }

    /// The frame's origin changed: reported to `placementChanged` once applied.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        let old = frame.origin
        super.setFrameOrigin(newOrigin)
        if old != newOrigin {
            placementChanged()
        }
    }

    /// The footer, or a view holding it, was hidden.
    override package func viewDidHide() {
        super.viewDidHide()
        placementChanged()
    }

    /// The footer, or a view holding it, was shown again.
    override package func viewDidUnhide() {
        super.viewDidUnhide()
        placementChanged()
    }

    /// Rows from the top, each the pane's width.
    override package func layout() {
        super.layout()
        let total = contentHeight
        var y = max(bounds.height - total, 0)
        for row in rows {
            let height = row.rowHeight(forWidth: bounds.width)
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
        if abs(total - reportedHeight) > 0.5 {
            reportedHeight = total
            invalidateIntrinsicContentSize()
            heightChanged()
        }
    }

    /// Carries out a line's fix; Details… shows its sentence from the row itself.
    private static func perform(_ action: HealthLine.Action, actions: any BannerActions) {
        switch action {
        case .fix(let button): actions.perform(button)
        case .details: break
        }
    }

    /// What a row's close ✕ calls: the card closes and the footer's owner dismisses the fact.
    private var dismissal: (HealthBanner) -> Void {
        { [weak self] fact in
            self?.closeDetail()
            self?.dismissed(fact)
        }
    }

    /// The drawn card of every line (C36's "N more…").
    private func showAll(from row: HealthLineRowView) {
        let actions = actions
        let list = HealthLinesPopoverController(lines: lines, options: options, dismiss: dismissal) { action in Self.perform(action, actions: actions) }
        present(list, label: "\(lines.count) lines", from: row)
    }

    /// The drawn card with a line's whole sentence (Details…): 15 pt `bodyText`, Slack's dialog text, 16 pt in.
    private func showDetails(_ text: String, from row: HealthLineRowView) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        label.textColor = FabricColor.color(.fixed(.bodyText))
        label.isSelectable = false
        let width = HealthDetailSurface.width - 2 * HealthDetailSurface.padding
        let size = label.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: HealthDetailSurface.width, height: size.height.rounded(.up) + 2 * HealthDetailSurface.padding))
        label.frame = CGRect(x: HealthDetailSurface.padding, y: HealthDetailSurface.padding, width: width, height: size.height.rounded(.up))
        container.addSubview(label)
        let controller = NSViewController()
        controller.view = container
        present(controller, label: text, from: row)
    }

    /// Shows `controller`'s view in Fabric's drawn card beside `row`, over the window's content; it closes on a click
    /// outside it, on Escape, and whenever the footer's lines change (as they do when the shown account leaves).
    private func present(_ controller: NSViewController, label: String, from row: HealthLineRowView) {
        closeDetail()
        guard row.isInWindow, let window = FormKit.window(of: row), let host = window.contentView else {
            return
        }
        let surface = HealthDetailSurface(content: controller, label: label) { [weak self] surface in
            if self?.detail === surface {
                self?.detail = nil
            }
        }
        surface.hostWindow = window
        surface.returnTo = HealthDetailSurface.owner(of: window.firstResponder) ?? row
        surface.runsDown = host.isFlipped
        surface.frame = host.bounds
        surface.autoresizingMask = [.width, .height]
        host.addSubview(surface)
        surface.place(beside: host.convert(row.bounds, from: row))
        detail = surface
        window.makeFirstResponder(surface)
    }

    /// Takes the drawn card down, if it shows.
    private func closeDetail() {
        let shown = detail
        detail = nil
        shown?.close()
    }

    /// The card goes when the footer leaves its window.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            closeDetail()
        }
    }
}

/// Fabric's own drawn card for the footer's "N more…" and Details… (DESIGN.md 3.20.2), in place of the system's popover:
/// Slack draws its own surfaces, a `cardBackground` card of radius 8 with a 1 pt `controlEdge` and `cardShadow`, 320 pt
/// wide, its leading edge 8 pt after the row it comes from and its bottom on the row's bottom, kept 8 pt inside the
/// window. It lies over the window's content in a clear layer that closes it on any click outside the card and on
/// Escape.
package final class HealthDetailSurface: NSView {
    /// The card's width.
    package static let width: CGFloat = 320
    /// The text's inset in a Details… card.
    package static let padding: CGFloat = 16
    /// The card's corner radius.
    package static let radius: CGFloat = 8
    /// The space between the card and the row, and the window's edges.
    package static let gap: CGFloat = 8

    /// The card.
    package let card = NSView()
    /// The content's clip, in the card's corners.
    private let clip = NSView()
    /// The content's controller, kept while the card shows.
    package let content: NSViewController
    /// Hears the card close.
    private let closed: (HealthDetailSurface) -> Void
    /// Whether the card has closed.
    package private(set) var isClosed = false
    /// The window the card shows in, whose first responder it is while it shows.
    weak var hostWindow: NSWindow?
    /// What had the keyboard before the card took it (the line's Details… pressed from the keyboard), given it back when
    /// the card closes, so the next Tab goes on from the footer line and VoiceOver's cursor is not left on nothing.
    weak var returnTo: NSResponder?
    /// Whether the card's coordinates run down, as its host's do, so a point in the host is a point in the card's layer.
    var runsDown = false

    /// The host's direction of y.
    override package var isFlipped: Bool {
        runsDown
    }

    /// A card showing `content`'s view, which VoiceOver reads as `label`; `closed` hears it go.
    package init(content: NSViewController, label: String, closed: @escaping (HealthDetailSurface) -> Void) {
        self.content = content
        self.closed = closed
        super.init(frame: .zero)
        card.wantsLayer = true
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerRadius = Self.radius
        clip.layer?.cornerCurve = .continuous
        let view = content.view
        card.frame = CGRect(origin: .zero, size: CGSize(width: Self.width, height: view.frame.height))
        clip.frame = card.bounds
        clip.autoresizingMask = [.width, .height]
        view.frame = clip.bounds
        view.autoresizingMask = [.width, .height]
        clip.addSubview(view)
        card.addSubview(clip)
        addSubview(card)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(label)
        setAccessibilityElement(false)
        paint()
    }

    /// Surfaces are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Places the card beside `anchor`, a rect in this view's coordinates: 8 pt after its trailing edge, its bottom on
    /// the anchor's bottom, kept 8 pt inside the bounds.
    package func place(beside anchor: CGRect) {
        let size = card.frame.size
        let x = min(anchor.maxX + Self.gap, bounds.width - size.width - Self.gap)
        let bottomAligned = isFlipped ? anchor.maxY - size.height : anchor.minY
        let y = min(max(bottomAligned, Self.gap), max(bounds.height - size.height - Self.gap, Self.gap))
        card.frame = CGRect(x: max(x, Self.gap), y: y, width: size.width, height: size.height)
    }

    /// Closes the card, once.
    package func close() {
        guard !isClosed else {
            return
        }
        isClosed = true
        if let hostWindow, hostWindow.firstResponder === self {
            // A view that left the window since cannot take the keyboard back; the window keeps it then.
            let back = returnTo.flatMap { responder -> NSResponder? in
                guard let view = responder as? NSView else {
                    return responder
                }
                return FormKit.window(of: view) === hostWindow && !view.isHiddenOrHasHiddenAncestor && !view.isDescendant(of: self) ? view : nil
            }
            hostWindow.makeFirstResponder(back)
        }
        removeFromSuperview()
        closed(self)
    }

    /// The responder to give the keyboard back to for `responder`: a text field's, not the window's shared field editor
    /// it was editing through.
    static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
            return field
        }
        return responder
    }

    /// Clicks on the card go to it; any other click lands here and closes it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isClosed else {
            return nil
        }
        // The layer fills its host from the host's origin in the host's direction, so the host's point is its own.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if card.frame.contains(local) {
            return super.hitTest(point)
        }
        return self
    }

    /// A click outside the card closes it.
    override package func mouseDown(with event: NSEvent) {
        close()
    }

    /// The card takes Escape.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// Escape closes the card.
    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The card's fill, edge and shadow in the current appearance.
    private func paint() {
        let appearance = DesignAppearance(effectiveAppearance)
        guard let layer = card.layer else {
            return
        }
        layer.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        layer.cornerRadius = Self.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = FabricColor.resolved(.controlEdge, in: appearance).color.cgColor
        let shadow = CardShadow.shadows(in: appearance).last
        layer.shadowOpacity = shadow == nil ? 0 : 1
        layer.shadowRadius = (shadow?.blur ?? 0) / 2
        layer.shadowOffset = CGSize(width: 0, height: -(shadow?.offsetY ?? 0))
        layer.shadowColor = shadow.map { NSColor(srgbRed: $0.colour.red, green: $0.colour.green, blue: $0.colour.blue, alpha: $0.colour.alpha).cgColor }
    }
}

/// The colours a line row draws in: the list pane's list roles, or the card roles inside a popover.
package enum HealthLinePalette: Sendable {
    /// On the list pane (C36): `listText`, `listMeta`, the pane's tone for its controls.
    case listPane
    /// Inside a popover: `bodyText`, `metaText`, the window's appearance.
    case popover

    /// The sentence's colour.
    var text: PaintRole {
        switch self {
        case .listPane: .theme(.listText)
        case .popover: .fixed(.bodyText)
        }
    }

    /// The glyphs' colour.
    var meta: PaintRole {
        switch self {
        case .listPane: .theme(.listMeta)
        case .popover: .fixed(.metaText)
        }
    }

    /// The progress bar's fill.
    var fill: PaintRole {
        switch self {
        case .listPane: .theme(.listTextUnread)
        case .popover: .fixed(.bodyText)
        }
    }

    /// A line's link: the pane's text colour on the list pane, as Slack's sidebar links; Fabric's `link` blue in the card.
    var link: PaintRole {
        switch self {
        case .listPane: .theme(.listText)
        case .popover: .fixed(.link)
        }
    }

    /// The progress bar's track.
    var track: PaintRole {
        switch self {
        case .listPane: .theme(.listTile)
        case .popover: .fixed(.tileFill)
        }
    }
}

/// Supplies account status, app symbols and the current controls to the kit's C36 line.
package final class HealthLineRowView: StatusLineView, PointerHoverable {
    /// The line's account fact, absent on the overflow disclosure.
    package let line: HealthLine?
    /// The host's close control, which supplies the pointer and key stop.
    package let dismissButton: HealthLineDismissButton?
    /// Reports pointer changes from the host window.
    private let pointerHover: PointerHover?
    /// Where Details… opens the complete sentence.
    var detailsAnchor: (HealthLineRowView, String) -> Void = { _, _ in }

    /// Resolves the current line's data and delegates all arrangement and painting to the kit.
    package init(
        line: HealthLine, palette: HealthLinePalette, options: DisplayOptionsSource = .shared, dismiss: ((HealthBanner) -> Void)? = nil,
        perform: @escaping (HealthLine.Action) -> Void
    ) {
        self.line = line
        let anchor = RowAnchor()
        let artwork = Self.artwork(line.glyph, palette: palette)
        let button = line.button.map { HealthLineLink(title: $0.title, ink: palette.link) }
        let close = line.dismissal != nil && dismiss != nil ? HealthLineDismissButton(palette: palette) : nil
        dismissButton = close
        pointerHover = close == nil ? nil : PointerHover(activity: .activeInActiveApp)
        let applyDismiss: () -> Void = {
            if let fact = line.dismissal {
                dismiss?(fact)
            }
        }
        super.init(
            text: line.text, placement: line.linkOnly ? .link : .line, glyph: artwork.glyph, attributes: Self.attributes(palette), font: FabricFont.font(.healthLine),
            progress: line.progress, wrapsFullText: line.wrapsFullText, button: button, dismissButton: close,
            look: { Self.look(palette, artwork: artwork, appearance: $0) },
            reducesMotion: { options.options.motion == .reduced },
            observeMotion: { follow in
                let registration = options.observe { follow($0.motion == .reduced) }
                return { registration.cancel() }
            },
            action: {
                guard let action = line.button?.action else { return }
                if case .details(let text) = action, let row = anchor.row {
                    row.detailsAnchor(row, text)
                }
                perform(action)
            },
            dismiss: applyDismiss)
        anchor.row = self
        close?.focusChanged = { [weak self, weak close] in self?.setDismissFocused(close?.hasKeyboardFocus == true) }
        pointerHover?.install(on: self)
    }

    /// The sidebar overflow disclosure, which asks its host to open the full list.
    package init(moreCount: Int, open: @escaping (HealthLineRowView) -> Void) {
        line = nil
        dismissButton = nil
        pointerHover = nil
        let anchor = RowAnchor()
        let text = "\(moreCount) more…"
        let palette = HealthLinePalette.listPane
        let button = HealthPlateButton(palette: palette)
        button.title = text
        let attributes = Self.attributes(palette)
        button.attributedTitle = NSAttributedString(string: text, attributes: attributes)
        let artwork = Artwork(glyph: Self.symbol(.ellipsisCircle), tint: palette.meta)
        super.init(
            text: text, accessibilityLabel: "\(moreCount) more", placement: .overflow, glyph: artwork.glyph,
            attributes: attributes, font: FabricFont.font(.healthLine), button: button,
            look: { Self.look(palette, artwork: artwork, appearance: $0) },
            action: {
                if let row = anchor.row { open(row) }
            })
        anchor.row = self
    }

    /// Rows are built from presentation data.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Forward the existing window hit test into the kit's dismiss affordance.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The label's C36 font and surface ink.
    private static func attributes(_ palette: HealthLinePalette) -> [NSAttributedString.Key: Any] {
        var attributes = FabricFont.attributes(.healthLine)
        attributes[.foregroundColor] = FabricColor.color(palette.text)
        return attributes
    }

    /// The native glyph paired with the theme role that tints it.
    private struct Artwork {
        /// A symbol or the native waiting state.
        let glyph: StatusLineView.Glyph
        /// The corresponding surface role. The spinner chooses its own tone.
        let tint: PaintRole?
    }

    /// The account projection supplies an artwork kind and the host resolves the corresponding symbol.
    private static func artwork(_ glyph: HealthLine.Glyph, palette: HealthLinePalette) -> Artwork {
        switch glyph {
        case .waiting: Artwork(glyph: .waiting, tint: nil)
        case .offline: Artwork(glyph: symbol(.wifiSlash), tint: palette.meta)
        case .weather: Artwork(glyph: symbol(.exclamationmarkTriangle), tint: palette.meta)
        case .attention: Artwork(glyph: symbol(.exclamationmarkTriangleFill, opaqueTint: palette == .listPane), tint: .fixed(.warningGlyph))
        case .syncing: Artwork(glyph: symbol(.arrowTriangle2Circlepath), tint: palette.meta)
        }
    }

    /// Resolves the existing Fabric symbol at C36's size.
    private static func symbol(_ name: SymbolName, opaqueTint: Bool = false) -> StatusLineView.Glyph {
        .symbol(FabricSymbol.image(SymbolUse(name, HealthLineMetrics.glyphSize)) ?? NSImage(), opaqueTint: opaqueTint)
    }

    /// Resolves the colours, including the list pane's native tint and solid warning colour.
    private static func look(_ palette: HealthLinePalette, artwork: Artwork, appearance native: NSAppearance) -> StatusLineLook {
        let appearance = DesignAppearance(native)
        let pane = palette == .listPane ? PaneTone.listPane(in: appearance) : nil
        let control = pane?.controlAppearance(contrast: appearance)
        let tintAppearance = artwork.tint == .fixed(.warningGlyph) ? pane?.controlDesignAppearance(contrast: appearance) ?? appearance : appearance
        return StatusLineLook(
            track: FabricColor.resolved(palette.track, in: appearance).color,
            progress: FabricColor.resolved(palette.fill, in: appearance).color,
            glyphAppearance: control, glyphTint: artwork.tint.map { FabricColor.resolved($0, in: tintAppearance).color })
    }
}

/// A footer line's action as Slack draws its sidebar's links: borderless, its words 12.5 pt Lato Bold and underlined in
/// `ink`, sized to the words; no bezel and no key equivalent. The pointing hand shows over it, and it acts on the first
/// click from another app, as AppKit's buttons do (none of the lines' fixes does anything another person sees).
package final class HealthLineLink: NSButton {
    /// The words' colour.
    package let ink: PaintRole
    /// The pointing hand while the pointer is over the link where a click reaches it.
    package let pointerHand = PointerHand()

    /// A link reading `title` in `ink`. The row can bind activation after construction.
    init(title: String, ink: PaintRole, target: AnyObject? = nil, action: Selector? = nil) {
        self.ink = ink
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        keyEquivalent = ""
        (cell as? NSButtonCell)?.highlightsBy = []
        paint()
        setFrameSize(intrinsicContentSize)
        pointerHand.install(on: self)
    }

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The words' font: the line's size in Lato Bold.
    package static var font: NSFont {
        FabricFont.font(size: FabricFont.font(.healthLine).pointSize, weight: .bold, design: .standard)
    }

    /// The words' size, at least 16 pt tall.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: attributedTitle.size().width.rounded(.up), height: max(attributedTitle.size().height.rounded(.up), 16))
    }

    /// The colour follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The underlined words in `ink`.
    private func paint() {
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: Self.font, .foregroundColor: FabricColor.color(ink), .underlineStyle: NSUnderlineStyle.single.rawValue])
    }
}

/// The row a line's button belongs to, set once the row exists.
@MainActor
private final class RowAnchor {
    /// The row.
    weak var row: HealthLineRowView?
}

/// The popover of every line (C36's "N more…"): each line with its glyph, sentence and button, in rank order.
package final class HealthLinesPopoverController: NSViewController {
    /// The lines.
    package let lines: [HealthLine]
    /// The rows.
    package private(set) var rows: [HealthLineRowView] = []
    /// What a row's button does.
    private let perform: (HealthLine.Action) -> Void
    /// What a dismissible row's close ✕ does.
    private let dismiss: ((HealthBanner) -> Void)?
    /// The display options the rows' spinners follow.
    private let options: DisplayOptionsSource

    /// The popover's content over `lines`, its spinners following `options`, a dismissible row's ✕ calling `dismiss`.
    package init(
        lines: [HealthLine], options: DisplayOptionsSource = .shared, dismiss: ((HealthBanner) -> Void)? = nil, perform: @escaping (HealthLine.Action) -> Void
    ) {
        self.lines = lines
        self.options = options
        self.dismiss = dismiss
        self.perform = perform
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// One row per line, 320 pt wide, 6 pt above and below.
    override package func loadView() {
        let width: CGFloat = 320
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: width, height: 10))
        var y: CGFloat = 6
        let perform = perform
        let options = options
        let dismiss = dismiss
        rows = lines.map { HealthLineRowView(line: $0, palette: .popover, options: options, dismiss: dismiss, perform: perform) }
        for row in rows {
            let height = row.rowHeight(forWidth: width)
            row.frame = CGRect(x: 0, y: y, width: width, height: height)
            row.autoresizingMask = [.width]
            container.addSubview(row)
            y += height
        }
        container.frame.size.height = y + 6
        view = container
    }
}

/// The footer as the list pane's bottom accessory (C36's API): its view is the footer, its height the footer's, and it
/// collapses to nothing while no line shows.
package final class HealthLinesViewController: NSSplitViewItemAccessoryViewController {
    /// The footer.
    package let footer: HealthLinesView
    /// The footer's height.
    private var height: NSLayoutConstraint?

    /// The accessory over `footer`.
    package init(footer: HealthLinesView) {
        self.footer = footer
        super.init(nibName: nil, bundle: nil)
        automaticallyAppliesContentInsets = false
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The footer is the view, as tall as its rows.
    override package func loadView() {
        let constraint = footer.heightAnchor.constraint(equalToConstant: footer.contentHeight(forWidth: MainSplitViewController.listWidth))
        constraint.isActive = true
        height = constraint
        view = footer
        isHidden = footer.rows.isEmpty
        footer.heightChanged = { [weak self] in
            self?.follow()
        }
    }

    /// Told the footer's height whenever it changes (0 with no line), so the list pane keeps its "Unread mentions"
    /// capsule 8 pt above the top line (3.4.8).
    package var heightFollower: (CGFloat) -> Void = { _ in }

    /// Follows the footer's height.
    private func follow() {
        let width = footer.bounds.width > 0 ? footer.bounds.width : MainSplitViewController.listWidth
        let content = footer.contentHeight(forWidth: width)
        height?.constant = content
        heightFollower(content)
        isHidden = footer.rows.isEmpty
        footer.needsLayout = true
        parent?.view.needsLayout = true
    }
}

/// A footer's plain button ("N more…", a line's close ✕): no fill at rest, a radius-4 plate of the pane's hover fill while
/// the pointer is over it where a click reaches it (`listHover` on the list pane, `rowHover` in the drawn card, as the
/// pane's rows and C67's plain buttons light) and that fill once more while it is pressed, and the pointing hand there
/// (`KeyStopButton`). It acts on the first click from another app, as AppKit's buttons do: neither opens nor hides
/// anything another person sees.
package class HealthPlateButton: KeyStopButton, PointerHoverable {
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// Where the button sits, which sets its plate's colour.
    package let palette: HealthLinePalette
    /// Whether the pointer is over the button where a click reaches it.
    package private(set) var isHovered = false {
        didSet { applyPlate() }
    }
    /// Whether the mouse is down on it: the cell's tracking highlights it.
    package private(set) var isPressed = false {
        didSet { applyPlate() }
    }

    /// A plain button on `palette`'s surface.
    package init(palette: HealthLinePalette) {
        self.palette = palette
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        pointerHover.install(on: self)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows or drops the plate as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed plate follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The state the plate draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// The plate's colour in `state` and `appearance`; clear at rest.
    package static func plate(on palette: HealthLinePalette, in state: ContentButtonState, appearance: DesignAppearance) -> NSColor {
        let hover: NSColor =
            switch palette {
            case .listPane: FabricColor.resolved(.listHover, in: appearance).color
            case .popover: FabricColor.resolved(.rowHover, in: appearance).color
            }
        switch state {
        case .rest: return .clear
        case .hovered: return hover
        case .pressed: return hover.withAlphaComponent(min(1, hover.alphaComponent * 2))
        }
    }

    /// The plate follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPlate()
    }

    /// The layer's fill for the state.
    private func applyPlate() {
        layer?.backgroundColor = Self.plate(on: palette, in: lookState, appearance: DesignAppearance(effectiveAppearance)).cgColor
    }
}

/// A dismissible footer line's close ✕ (C36): `xmark` 10 pt in the pane's meta colour on a 16 pt plain button, its plate
/// under the pointer, labelled and tipped "Dismiss". It tells its row when it takes or loses keyboard focus, since the
/// row draws it then as on hover.
package final class HealthLineDismissButton: HealthPlateButton {
    /// Told when the button took or lost keyboard focus.
    var focusChanged: () -> Void = {}
    /// Whether the button has keyboard focus.
    package private(set) var hasKeyboardFocus = false {
        didSet { focusChanged() }
    }
    /// A close ✕ on `palette`'s surface whose owner wires activation.
    override package init(palette: HealthLinePalette) {
        super.init(palette: palette)
        image = FabricSymbol.image(SymbolUse(.xmark, 10))
        imagePosition = .imageOnly
        contentTintColor = FabricColor.color(palette.meta)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The ✕'s tint follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        contentTintColor = FabricColor.color(palette.meta)
    }

    /// Taking focus draws the ✕.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            hasKeyboardFocus = true
        }
        return became
    }

    /// Losing focus lets the row hide it again.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            hasKeyboardFocus = false
        }
        return resigned
    }
}
