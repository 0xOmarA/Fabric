package import AppKit
package import FabricPresentation

/// The footer lines of the list pane [C36] (DESIGN.md 3.20.2): tier-1 and tier-2 facts at the foot of the pane, read
/// as its last rows. At most two rows show, highest-ranked on top; with three or more lines the second row is "N more…",
/// which opens Fabric's own drawn card listing every line (`HealthDetailSurface`, never the system's popover). The lowest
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
    package static let bottomInset: CGFloat = 8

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
        if lines.count <= Self.maximumRows {
            rows = lines.map {
                HealthLineRowView(line: $0, palette: .listPane, options: options, dismiss: dismiss) { action in Self.perform(action, actions: actions) }
            }
        } else {
            let first = HealthLineRowView(line: lines[0], palette: .listPane, options: options, dismiss: dismiss) { action in
                Self.perform(action, actions: actions)
            }
            let more = HealthLineRowView(moreCount: lines.count - 1) { [weak self] row in self?.showAll(from: row) }
            rows = [first, more]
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

/// One footer row (C36): 28 pt (36 with a progress bar); the glyph at 13 pt centred in x 16 to 34; the sentence from
/// x 42 in 12.5 pt, on one line where it fits and on two where the pane is too narrow for it, as Slack's sidebar foot
/// lines wrap (the row as tall as its lines, the glyph on the first), tail-truncated after the second, its whole
/// sentence in the tooltip; at most one action,
/// drawn as Slack draws its sidebar's links ("Learn more" under the sidebar's trial card, `sidebar/057`): 12.5 pt Lato
/// Bold, underlined, in the pane's text colour (Fabric's `link` blue in the drawn list of every line), never the
/// system's push button, its trailing edge 16 pt from the pane's edge, no key equivalent.
///
/// A dismissible line (only "This Mac isn't verified", 3.14.15) has a close ✕ (`xmark` 10 pt in the pane's meta colour on
/// a 16 pt plain button, 4 pt before the line's link), drawn while the pointer is over the row and while the ✕ has
/// keyboard focus, and VoiceOver's custom action "Dismiss" on the row. Its space is kept while it is not drawn, so the
/// pointer lays nothing out.
package final class HealthLineRowView: NSView, PointerHoverable {
    /// The line, nil for the "N more…" row.
    package let line: HealthLine?
    /// A dismissible line's close ✕.
    package let dismissButton: HealthLineDismissButton?
    /// The row's hover, for a dismissible line only: it shows the ✕.
    private let pointerHover: PointerHover?
    /// Whether the pointer is over the row where a click reaches it.
    package private(set) var isHovered = false
    /// The glyph.
    package let glyph: NSView
    /// The sentence (or the "N more…" title).
    package let label: NSTextField
    /// The line's link, or the "N more…" row's plain button.
    package let button: NSButton?
    /// The progress bar's track and fill.
    package let bar: (track: NSView, fill: NSView)?
    /// The colours.
    private let palette: HealthLinePalette
    /// The glyph's colour role, resolved at each appearance change; nil for the spinner.
    private let glyphTint: PaintRole?
    /// Keeps the button's target alive.
    private var target: ClosureButtonTarget?
    /// The display options the waiting spinner follows.
    private let options: DisplayOptionsSource
    /// The spinner's following of `options` while the row is in a window.
    private var motion: DisplayOptionsRegistration?
    /// Where Details… shows its sentence.
    var detailsAnchor: (HealthLineRowView, String) -> Void = { _, _ in }
    /// Whether the row is in a window, so a popover can show from it.
    private(set) var isInWindow = false

    /// A row's height without and with a bar.
    package static let height: CGFloat = 28
    /// A row with a progress bar.
    package static let progressHeight: CGFloat = 36

    /// The close ✕'s side.
    package static let dismissSide: CGFloat = 16
    /// The close ✕'s gap before the line's link.
    package static let dismissGap: CGFloat = 4
    /// The close ✕'s label, tooltip and VoiceOver action.
    package static let dismissLabel = "Dismiss"

    /// The row of `line`, a waiting line's spinner following `options`; its button calls `perform`, and a dismissible
    /// line's close ✕ calls `dismiss` with its fact (no ✕ without `dismiss`).
    package init(
        line: HealthLine, palette: HealthLinePalette, options: DisplayOptionsSource = .shared, dismiss: ((HealthBanner) -> Void)? = nil,
        perform: @escaping (HealthLine.Action) -> Void
    ) {
        self.line = line
        self.palette = palette
        self.options = options
        glyph = Self.glyphView(line.glyph, palette: palette)
        glyphTint = Self.tint(of: line.glyph, palette: palette)
        label = Self.label(line.text, palette: palette)
        if let progress = line.progress {
            let track = NSView(), fill = NSView()
            for part in [track, fill] {
                part.wantsLayer = true
                part.layer?.cornerRadius = 2
            }
            bar = (track, fill)
            fill.frame.size.width = CGFloat(progress)
        } else {
            bar = nil
        }
        let anchor = RowAnchor()
        var target: ClosureButtonTarget?
        var made: NSButton?
        if let (title, action) = line.button {
            let run = ClosureButtonTarget {
                if case .details(let text) = action, let row = anchor.row {
                    row.detailsAnchor(row, text)
                }
                perform(action)
            }
            target = run
            made = HealthLineLink(title: title, ink: palette.link, target: run, action: #selector(ClosureButtonTarget.run(_:)))
        }
        button = made
        self.target = target
        if let fact = line.dismissal, let dismiss {
            let close = HealthLineDismissButton(palette: palette) { dismiss(fact) }
            dismissButton = close
            pointerHover = PointerHover(activity: .activeInActiveApp)
        } else {
            dismissButton = nil
            pointerHover = nil
        }
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: Self.height))
        anchor.row = self
        configure(label: line.text)
        (glyph as? WaitingSpinner)?.follow(options.options.motion)
        if let dismissButton {
            addSubview(dismissButton)
            dismissButton.focusChanged = { [weak self] in self?.showDismiss() }
            pointerHover?.install(on: self)
            showDismiss()
        }
    }

    /// The close ✕ as the row's action, through the getter, which is what an outside client (VoiceOver) asks: a list set
    /// on the row never reached one (lint L44).
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let dismissButton else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: Self.dismissLabel) { [weak dismissButton] in
                dismissButton?.performClick(nil)
                return true
            }
        ]
    }

    /// Shows the close ✕ while the pointer is over the row.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
        showDismiss()
    }

    /// The close ✕ is drawn while the pointer is over the row or the ✕ has keyboard focus, and kept in its place
    /// otherwise, so it stays a key-view stop.
    private func showDismiss() {
        guard let dismissButton else {
            return
        }
        dismissButton.alphaValue = isHovered || dismissButton.hasKeyboardFocus ? 1 : 0
    }

    /// Whether the close ✕ is drawn now (tests).
    package var showsDismiss: Bool {
        (dismissButton?.alphaValue ?? 0) > 0
    }

    /// The "N more…" row: `ellipsis.circle` and a plain button that opens the popover of every line.
    package init(moreCount: Int, open: @escaping (HealthLineRowView) -> Void) {
        line = nil
        palette = .listPane
        options = .shared
        glyph = Self.symbolView(SymbolUse(.ellipsisCircle, 13), tint: palette.meta)
        glyphTint = palette.meta
        label = Self.label("\(moreCount) more…", palette: .listPane)
        bar = nil
        let button = HealthPlateButton(palette: .listPane)
        button.title = "\(moreCount) more…"
        var attributes = FabricFont.attributes(.healthLine)
        attributes[.foregroundColor] = FabricColor.color(HealthLinePalette.listPane.text)
        button.attributedTitle = NSAttributedString(string: "\(moreCount) more…", attributes: attributes)
        self.button = button
        dismissButton = nil
        pointerHover = nil
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: Self.height))
        let run = ClosureButtonTarget { [weak self] in
            guard let self else {
                return
            }
            open(self)
        }
        target = run
        button.target = run
        button.action = #selector(ClosureButtonTarget.run(_:))
        label.isHidden = true
        configure(label: "\(moreCount) more")
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The row's height in a pane `width` wide: 28 pt, 36 pt with a bar, the sentence and the button under it when
    /// the two do not fit on one line, or the sentence's two lines when it does not fit on one.
    package func rowHeight(forWidth width: CGFloat) -> CGFloat {
        if let stacked = stackedLayout(forWidth: width) {
            return stacked.button.maxY + 7
        }
        if let wrapped = wrappedLabel(forWidth: width) {
            return wrapped.maxY + 7
        }
        return bar == nil ? Self.height : Self.progressHeight
    }

    /// The row's height at its own width.
    package var rowHeight: CGFloat {
        rowHeight(forWidth: bounds.width)
    }

    /// The sentence's and the button's frames when the button does not fit after the sentence (a pane narrower than the
    /// two): the sentence on up to two lines from x 42 to the edge less 16, the button under it at x 42; nil when the
    /// row keeps one line.
    func stackedLayout(forWidth width: CGFloat) -> (label: CGRect, button: CGRect)? {
        guard let button, line != nil else {
            return nil
        }
        let buttonSize = button.fittingSize
        let natural = label.attributedStringValue.size().width.rounded(.up)
        let close = dismissButton == nil ? 0 : Self.dismissSide + Self.dismissGap
        guard 42 + natural + 8 + close + buttonSize.width + 16 > width else {
            return nil
        }
        let textWidth = max(width - 42 - 16, 0)
        let textHeight = label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: textWidth, height: 200)).height.rounded(.up) ?? 16
        let labelFrame = CGRect(x: 42, y: 7, width: textWidth, height: textHeight)
        let buttonFrame = CGRect(x: 42 + close, y: labelFrame.maxY + 2, width: min(buttonSize.width, max(textWidth - close, 0)), height: buttonSize.height)
        return (labelFrame, buttonFrame)
    }

    /// The sentence's frame when a line without a button or a bar does not fit its sentence on one line at `width`: up
    /// to two lines from x 42 to the edge less 16, from 7 pt below the row's top, as Slack's sidebar foot lines wrap
    /// (`sidebar/041`); nil when the sentence fits.
    func wrappedLabel(forWidth width: CGFloat) -> CGRect? {
        guard button == nil, bar == nil, line != nil else {
            return nil
        }
        let textWidth = max(width - 42 - 16, 0)
        // The label's cell keeps 2 pt of padding on each side of its text.
        let natural = label.attributedStringValue.size().width.rounded(.up) + 4
        guard natural > textWidth else {
            return nil
        }
        let measured = label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: textWidth, height: 200)).height.rounded(.up) ?? 16
        let twoLines = (2 * NSLayoutManager().defaultLineHeight(for: FabricFont.font(.healthLine))).rounded(.up)
        return CGRect(x: 42, y: 7, width: textWidth, height: min(measured, twoLines))
    }

    /// Adds the parts and the row's accessibility group.
    private func configure(label text: String) {
        for view in [glyph, label] + [button].compactMap({ $0 }) {
            addSubview(view)
        }
        if let bar {
            addSubview(bar.track)
            addSubview(bar.fill)
        }
        label.toolTip = text
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
        applyColours()
    }

    /// The sentence's label: up to two lines, the last tail-truncated.
    private static func label(_ text: String, palette: HealthLinePalette) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        var attributes = FabricFont.attributes(.healthLine)
        attributes[.foregroundColor] = FabricColor.color(palette.text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        attributes[.paragraphStyle] = paragraph
        label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        label.usesSingleLineMode = false
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.hideFromVoiceOver()
        return label
    }

    /// The glyph of `glyph`: a small spinner for waiting (C36, as the timeline's spinners do), which the row starts as
    /// Reduce Motion allows, else its symbol.
    private static func glyphView(_ glyph: HealthLine.Glyph, palette: HealthLinePalette) -> NSView {
        switch glyph {
        case .waiting:
            let spinner = WaitingSpinner()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.isDisplayedWhenStopped = true
            spinner.hideFromVoiceOver()
            return spinner
        case .offline: return symbolView(SymbolUse(.wifiSlash, 13), tint: palette.meta)
        case .weather: return symbolView(SymbolUse(.exclamationmarkTriangle, 13), tint: palette.meta)
        case .attention: return symbolView(SymbolUse(.exclamationmarkTriangleFill, 13), tint: .fixed(.warningGlyph))
        }
    }

    /// The colour role of `glyph`'s symbol: the list's meta role for waiting and weather, the warning glyph for tier 2.
    private static func tint(of glyph: HealthLine.Glyph, palette: HealthLinePalette) -> PaintRole? {
        switch glyph {
        case .waiting: nil
        case .offline, .weather: palette.meta
        case .attention: .fixed(.warningGlyph)
        }
    }

    /// A symbol at its own size, tinted with `tint` (none for multicolour).
    private static func symbolView(_ symbol: SymbolUse, tint: PaintRole?) -> NSImageView {
        let view = SolidGlyphView(image: FabricSymbol.image(symbol) ?? NSImage())
        view.imageScaling = .scaleNone
        if let tint {
            view.contentTintColor = FabricColor.color(tint)
        }
        view.hideFromVoiceOver()
        return view
    }

    /// The glyph centred in x 16 to 34, the sentence from x 42, the button 16 pt from the trailing edge, the bar 4 pt
    /// under the sentence from x 42 to the edge less 16.
    override package func layout() {
        super.layout()
        let lineHeight: CGFloat = Self.height
        let glyphSize = (glyph as? NSProgressIndicator) != nil ? CGSize(width: 13, height: 13) : glyph.fittingSize
        glyph.frame = CGRect(
            x: (25 - glyphSize.width / 2).rounded(), y: ((lineHeight - glyphSize.height) / 2).rounded(), width: glyphSize.width, height: glyphSize.height)
        let firstLineGlyph = { (label: CGRect) -> CGFloat in
            (label.minY + (FabricFont.font(.healthLine).ascender - FabricFont.font(.healthLine).capHeight / 2) - glyphSize.height / 2).rounded()
        }
        if let stacked = stackedLayout(forWidth: bounds.width), let button {
            glyph.frame.origin.y = firstLineGlyph(stacked.label)
            label.frame = stacked.label
            button.frame = stacked.button
            placeDismiss(before: stacked.button)
            applyColours()
            return
        }
        if let wrapped = wrappedLabel(forWidth: bounds.width) {
            glyph.frame.origin.y = firstLineGlyph(wrapped)
            label.frame = wrapped
            applyColours()
            return
        }
        var textEnd = bounds.width - 16
        if let button, line != nil {
            let size = button.fittingSize
            button.frame = CGRect(x: bounds.width - 16 - size.width, y: ((lineHeight - size.height) / 2).rounded(), width: size.width, height: size.height)
            placeDismiss(before: button.frame)
            textEnd = (dismissButton?.frame.minX ?? button.frame.minX) - 8
        } else if let button {
            let size = button.fittingSize
            button.frame = CGRect(x: 42, y: ((lineHeight - size.height) / 2).rounded(), width: min(size.width, max(bounds.width - 58, 0)), height: size.height)
        }
        let textHeight = FabricFont.font(.healthLine).boundingRectForFont.height.rounded(.up)
        label.frame = CGRect(x: 42, y: ((lineHeight - textHeight) / 2).rounded(), width: max(textEnd - 42, 0), height: textHeight)
        if let bar, let progress = line?.progress {
            let width = max(bounds.width - 16 - 42, 0)
            let y = label.frame.maxY + 4
            bar.track.frame = CGRect(x: 42, y: y, width: width, height: 4)
            bar.fill.frame = CGRect(x: 42, y: y, width: (width * CGFloat(progress)).rounded(), height: 4)
        }
        applyColours()
    }

    /// The close ✕ 4 pt before the link, centred on it.
    private func placeDismiss(before link: CGRect) {
        dismissButton?.frame = CGRect(
            x: link.minX - Self.dismissGap - Self.dismissSide, y: (link.midY - Self.dismissSide / 2).rounded(), width: Self.dismissSide, height: Self.dismissSide)
    }

    /// The bar's width share (tests).
    package var barFillWidth: CGFloat? {
        bar?.fill.frame.width
    }

    /// The bar's track width (tests).
    package var barTrackWidth: CGFloat? {
        bar?.track.frame.width
    }

    /// The tier-2 glyph's symbol.
    private static let attentionSymbol = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13))

    /// `symbol` painted in `colour` as a plain image: the pane's glass draws a template symbol in its own vibrant
    /// colour whatever its tint, which would grey the tier-2 warning colour.
    private static func painted(_ symbol: NSImage, _ colour: NSColor) -> NSImage {
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Notes whether the row goes into a window; while it is in one, a waiting line's spinner follows Reduce Motion as
    /// it changes.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        isInWindow = newWindow != nil
        motion?.cancel()
        motion = nil
        guard newWindow != nil, let spinner = glyph as? WaitingSpinner else {
            return
        }
        spinner.follow(options.options.motion)
        motion = options.observe { [weak spinner] options in
            spinner?.follow(options.motion)
        }
    }

    /// Re-resolves the layer colours and the controls' tone.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The bar's colours in the view's appearance, and the pane's tone for its controls.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        if let bar {
            bar.track.layer?.backgroundColor = FabricColor.resolved(palette.track, in: appearance).color.cgColor
            bar.fill.layer?.backgroundColor = FabricColor.resolved(palette.fill, in: appearance).color.cgColor
        }
        guard case .listPane = palette else {
            if let glyphTint, let image = glyph as? NSImageView {
                image.contentTintColor = FabricColor.resolved(glyphTint, in: appearance).color
            }
            return
        }
        let paneTone = PaneTone.listPane(in: appearance)
        let tone = paneTone.controlAppearance(contrast: appearance)
        glyph.appearance = tone
        if let glyphTint, let image = glyph as? NSImageView {
            if glyphTint == .fixed(.warningGlyph), let base = Self.attentionSymbol {
                image.image = Self.painted(base, FabricColor.resolved(glyphTint, in: paneTone.controlDesignAppearance(contrast: appearance)).color)
            } else {
                image.contentTintColor = FabricColor.resolved(glyphTint, in: appearance).color
            }
        }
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

    /// A link reading `title` in `ink` that sends `action` to `target`.
    init(title: String, ink: PaintRole, target: AnyObject, action: Selector) {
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

/// A line's glyph that draws in its own tint: the pane's glass would otherwise draw a template symbol vibrant, which
/// greys the tier-2 warning colour.
private final class SolidGlyphView: NSImageView {
    /// No vibrancy.
    override var allowsVibrancy: Bool {
        false
    }
}

/// A waiting line's spinner, which says whether it spins (AppKit does not). It is the health area's one looping
/// animation, so under Reduce Motion it rests on its static frame (DESIGN.md 3.20.7).
package final class WaitingSpinner: NSProgressIndicator {
    /// Whether `startAnimation` ran last.
    package private(set) var isSpinning = false

    /// Spins under standard motion; rests on its static frame (`isDisplayedWhenStopped`) under Reduce Motion.
    package func follow(_ motion: MotionSetting) {
        switch motion {
        case .standard:
            if !isSpinning {
                startAnimation(nil)
            }
        case .reduced:
            if isSpinning {
                stopAnimation(nil)
            }
        }
    }

    /// Starts spinning.
    override package func startAnimation(_ sender: Any?) {
        super.startAnimation(sender)
        isSpinning = true
    }

    /// Stops spinning.
    override package func stopAnimation(_ sender: Any?) {
        super.stopAnimation(sender)
        isSpinning = false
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
    /// Keeps the press's target alive.
    private let run: ClosureButtonTarget

    /// A close ✕ on `palette`'s surface whose press calls `dismiss`.
    init(palette: HealthLinePalette, dismiss: @escaping () -> Void) {
        run = ClosureButtonTarget(dismiss)
        super.init(palette: palette)
        image = FabricSymbol.image(SymbolUse(.xmark, 10))
        imagePosition = .imageOnly
        contentTintColor = FabricColor.color(palette.meta)
        target = run
        action = #selector(ClosureButtonTarget.run(_:))
        toolTip = HealthLineRowView.dismissLabel
        setVoiceOverLabel(HealthLineRowView.dismissLabel)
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
