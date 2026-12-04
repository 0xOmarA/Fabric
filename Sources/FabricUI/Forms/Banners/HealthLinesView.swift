package import AppKit
package import FabricComponents
package import FabricPresentation
internal import FabricStrings

/// The footer lines of the list pane [C36] (DESIGN.md 3.20.2): tier-1 and tier-2 facts at the foot of the pane, read
/// as its last rows. A pinned line (one that needs the person now, then a running sync's share) always shows whole, first;
/// the other lines take the rows left of `rowLimit`, highest-ranked on top, and those that do not fit stand as "N more…"
/// (`HealthLine.footerRows(_:limit:)`), which opens Fabric's own drawn card listing every line (`HealthDetailSurface`, never the system's popover). The lowest
/// row's bottom is 8 pt above the pane's bottom edge. The host supplies the palette for the backing surface.
///
/// ```swift
/// let footer = HealthLinesView(actions: appActions)
/// footer.show([HealthLine.of(.offline, wording: wording)])
/// ```
package final class HealthLinesView: StatusLineStackView {
    /// The lines, highest-ranked first.
    package private(set) var lines: [HealthLine] = []
    /// The rows drawn, top to bottom (a line's row, or the "N more…" row).
    package private(set) var rows: [HealthLineRowView] = []
    /// Where the buttons lead.
    private let actions: any BannerActions
    /// The display options the waiting spinners follow (Reduce Motion rests them, 3.20.7).
    private let options: DisplayOptionsSource
    /// The surface the footer is drawn against.
    package private(set) var palette: HealthLinePalette = .listPane
    /// Called with the fact of a dismissible line whose close ✕ (or VoiceOver's Dismiss) was pressed.
    package var dismissed: (HealthBanner) -> Void = { _ in }
    /// The drawn card of every line or of a line's whole sentence, while it shows.
    package private(set) var detail: HealthDetailSurface?
    /// The detail stays mounted while this same row survives a refresh.
    private weak var detailAnchor: HealthLineRowView?

    /// An empty footer whose buttons act through `actions` and whose spinners follow `options`.
    package init(actions: any BannerActions, options: DisplayOptionsSource = .shared) {
        self.actions = actions
        self.options = options
        super.init()
    }

    /// Footers are built in code only.
    package required init?(coder: NSCoder) {
        nil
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
        show(current, palette: palette)
    }

    /// Shows `lines`, highest-ranked first, with colours for the current sidebar surface.
    package func show(_ lines: [HealthLine], palette: HealthLinePalette? = nil) {
        let palette = palette ?? self.palette
        guard lines != self.lines || palette != self.palette else {
            return
        }
        self.lines = lines
        let prior = palette == self.palette ? rows : []
        self.palette = palette
        let fitted = HealthLine.footerRows(lines, limit: rowLimit)
        let visible = fitted.shown
        let actions = actions
        let dismiss = dismissal
        let options = options
        var next = HealthLineRowView.reconcile(visible, keeping: prior) { line in
            HealthLineRowView(line: line, palette: palette, options: options, dismiss: dismiss) { action in
                Self.perform(action, actions: actions)
            }
        }
        if fitted.folded > 0 {
            let count = fitted.folded
            let more = prior.last.flatMap { $0.line == nil ? $0 : nil }
                ?? HealthLineRowView(moreCount: count, palette: palette) { [weak self] row in self?.showAll(from: row) }
            let remaining = lines.filter { !visible.contains($0) }
            let permission = remaining.compactMap { line -> String? in
                switch line.button?.action {
                case .fix(.requestNotificationPermission): L10n.healthAllowNotifications()
                case .fix(.openNotificationPermissionSettings): L10n.healthNotificationsOff()
                default: nil
                }
            }.first
            let title = permission ?? L10n.healthMoreNotices(count: count)
            let spoken = count > 1 ? L10n.healthNoticeSummary(subject: title, count: count) : title
            more.updateOverflow(text: title, spoken: spoken)
            next.append(more)
        }
        let anchorLost = detailAnchor.map { anchor in !next.contains(where: { $0 === anchor }) } ?? false
        let added = next.filter { row in !prior.contains(where: { $0 === row }) }
        rows = next
        installRows(rows)
        if anchorLost {
            closeDetail()
        }
        for row in added {
            row.detailsAnchor = { [weak self] row, text in self?.showDetails(text, from: row) }
        }
        if let detail, let popover = detail.content as? HealthLinesPopoverController {
            popover.update(lines)
            detail.card.setAccessibilityLabel(L10n.healthAccountNotices(count: lines.count))
            positionDetail()
        }
    }

    /// Keeps the detail aligned when the footer's origin changes.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        positionDetail()
    }

    /// Losing the footer's visibility also loses the detail anchor.
    override package func viewDidHide() {
        super.viewDidHide()
        closeDetail()
    }

    /// Keeps the detail aligned after applying the shared row placement.
    override package func layout() {
        super.layout()
        positionDetail()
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
        let list = HealthLinesPopoverController(lines: lines, options: options, dismiss: dismissal) { [weak self, weak row] action in
            if case .details(let text) = action, let row {
                self?.showDetails(text, from: row)
            } else {
                Self.perform(action, actions: actions)
            }
        }
        present(list, label: L10n.healthAccountNotices(count: lines.count), from: row)
    }

    /// The drawn card with a line's whole sentence (Details…): 15 pt `bodyText`, Slack's dialog text, 16 pt in.
    private func showDetails(_ text: String, from row: HealthLineRowView) {
        let controller = NSViewController()
        controller.view = HealthDetailBody(
            sentence: text, font: FabricFont.font(size: HealthDetailBody.sentenceSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.fixed(.bodyText)))
        present(controller, label: L10n.healthAccountNotices(count: 1), from: row)
    }

    /// Shows `controller`'s view in Fabric's drawn card beside `row`, over the window's content; it closes on a click
    /// outside it, on Escape, when its anchor leaves, or when the account changes.
    private func present(_ controller: NSViewController, label: String, from row: HealthLineRowView) {
        closeDetail()
        guard row.isInWindow, let window = FormKit.window(of: row), let host = window.contentView else {
            return
        }
        let surface = Self.makeDetailSurface(content: controller, label: label) { [weak self] surface in
            if self?.detail === surface {
                self?.detail = nil
                self?.detailAnchor = nil
            }
        }
        detail = surface
        detailAnchor = row
        surface.mount(in: window, over: host, beside: host.convert(row.bounds, from: row), fallbackFocus: row)
    }

    /// Resolves native appearance for the component that draws and closes the card.
    package static func makeDetailSurface(
        content: NSViewController, label: String, closed: @escaping (HealthDetailSurface) -> Void
    ) -> HealthDetailSurface {
        HealthDetailSurface(content: content, label: label, look: { native in
            let appearance = DesignAppearance(native)
            let shadow = CardShadow.shadows(in: appearance).last.map {
                (colour: $0.colour.color, radius: $0.blur / 2, y: -$0.offsetY)
            }
            return HealthDetailSurface.Look(
                fill: FabricColor.resolved(.cardBackground, in: appearance).color,
                edge: FabricColor.resolved(.controlEdge, in: appearance).color, shadow: shadow)
        }, closed: closed)
    }

    /// Keeps the card on the same disclosure when its placement or content height changes.
    private func positionDetail() {
        if let detail, let detailAnchor {
            detail.follow(anchor: detailAnchor)
        }
    }

    /// Takes the drawn card down when its account or anchor leaves.
    package func closeDetail() {
        let shown = detail
        detail = nil
        detailAnchor = nil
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

/// The colours a line row draws in: the list pane's list roles, or the card roles inside a popover.
package enum HealthLinePalette: Sendable {
    /// On the list pane (C36): `listText`, `listMeta`, the pane's tone for its controls.
    case listPane
    /// On the Mentions card and the Direct Messages pane, resolved against the window's appearance.
    case mentions
    /// Inside a popover: `bodyText`, `metaText`, the window's appearance.
    case popover

    /// The sentence's colour.
    var text: PaintRole {
        switch self {
        case .listPane: .theme(.listText)
        case .mentions, .popover: .fixed(.bodyText)
        }
    }

    /// The glyphs' colour.
    var meta: PaintRole {
        switch self {
        case .listPane: .theme(.listMeta)
        case .mentions, .popover: .fixed(.metaText)
        }
    }

    /// The progress bar's fill.
    var fill: PaintRole {
        switch self {
        case .listPane: .theme(.listTextUnread)
        case .mentions, .popover: .fixed(.bodyText)
        }
    }

    /// A line's link: the pane's text colour on the list pane, as Slack's sidebar links; Fabric's `link` blue in the card.
    var link: PaintRole {
        switch self {
        case .listPane: .theme(.listText)
        case .mentions, .popover: .fixed(.link)
        }
    }

    /// The progress bar's track.
    var track: PaintRole {
        switch self {
        case .listPane: .theme(.listTile)
        case .mentions, .popover: .fixed(.tileFill)
        }
    }
}

/// Supplies account status, app symbols and the current controls to the kit's C36 line.
package final class HealthLineRowView: StatusLineView, PointerHoverable {
    /// The line's account fact, absent on the overflow disclosure.
    package private(set) var line: HealthLine?
    /// The host's close control, which supplies the pointer and key stop.
    package let dismissButton: IconButton?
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
        let button = line.button.map { ContentLinkButton(title: $0.title, font: Self.actionFont, ink: palette.link, underline: .always, role: .status) }
        button?.toolTip = line.help
        button?.setAccessibilityHelp(line.help)
        let close = line.dismissal != nil && dismiss != nil ? Self.dismissButton(on: palette) : nil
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
        close?.focusChanged = { [weak self] focused in self?.setDismissFocused(focused) }
        pointerHover?.install(on: self)
    }

    /// The line's ✕: an icon button on the surface's own hover, its glyph in the surface's secondary ink.
    private static func dismissButton(on palette: HealthLinePalette) -> IconButton {
        let close = IconButton(
            symbol: SymbolUse(.xmark, StatusLineView.dismissMarkSize), label: "", shape: IconButtonShape(side: StatusLineView.dismissSide, radius: 4),
            hover: .pointer(.activeInActiveApp))
        close.reach = .local
        let hover: @Sendable (NSAppearance) -> NSColor = { HealthPlateButton.hoverInk(on: palette, in: DesignAppearance($0)) }
        close.colours = IconButtonColours(
            ink: FabricColor.color(palette.meta), hover: NSColor(name: nil, dynamicProvider: hover),
            pressed: NSColor(name: nil) { StatusPlateButton.plate(for: .pressed, hover: hover($0)) })
        return close
    }

    /// A status remedy uses the line font in bold.
    private static var actionFont: NSFont {
        FabricFont.font(size: FabricFont.font(.healthLine).pointSize, weight: .bold, design: .standard)
    }

    /// The sidebar overflow disclosure, which asks its host to open the full list.
    package init(moreCount: Int, palette: HealthLinePalette = .listPane, open: @escaping (HealthLineRowView) -> Void) {
        line = nil
        dismissButton = nil
        pointerHover = nil
        let anchor = RowAnchor()
        let text = "\(moreCount) more…"
        let button = HealthPlateButton(palette: palette)
        button.title = text
        let attributes = Self.attributes(palette)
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

    /// A determinate row keeps its identity while the same operation advances.
    private func canPresent(_ fact: HealthLine) -> Bool {
        guard let line else {
            return false
        }
        return line == fact || (line.progress != nil && fact.progress != nil && line.glyph == fact.glyph
            && line.button == nil && fact.button == nil && line.dismissal == nil && fact.dismissal == nil)
            || (line.progress == nil && fact.progress == nil && line.isSameFact(as: fact))
    }

    /// Keeps each row where its fact or progress operation still exists.
    static func reconcile(
        _ facts: [HealthLine], keeping existing: [HealthLineRowView], make: (HealthLine) -> HealthLineRowView
    ) -> [HealthLineRowView] {
        var available = existing
        return facts.map { fact in
            guard let index = available.firstIndex(where: { $0.canPresent(fact) }) else {
                return make(fact)
            }
            let row = available.remove(at: index)
            if let fraction = fact.progress, row.line != fact {
                row.line = fact
                row.updateProgress(fraction, text: fact.text)
            } else if row.line != fact {
                // The same fact in other words (the history sync's share): the row stays the element VoiceOver rests on.
                row.line = fact
                row.updateWords(text: fact.text, buttonTitle: fact.button?.title)
                row.button?.toolTip = fact.help
                row.button?.setAccessibilityHelp(fact.help)
            }
            return row
        }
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
            glyphAppearance: control, glyphTint: artwork.tint.map { FabricColor.resolved($0, in: tintAppearance).color },
            text: FabricColor.resolved(palette.text, in: appearance).color)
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
    package private(set) var lines: [HealthLine]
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

    /// The kit uses the same row measure for each of the detail's current facts.
    override package func loadView() {
        rows = makeRows()
        view = HealthDetailBody(rows: rows)
    }

    /// Updates only the rows whose status has changed.
    func update(_ lines: [HealthLine]) {
        self.lines = lines
        rows = makeRows()
        (view as? HealthDetailBody)?.installRows(rows)
    }

    /// Keeps each row where its fact or operation still exists.
    private func makeRows() -> [HealthLineRowView] {
        HealthLineRowView.reconcile(lines, keeping: rows) { line in
            HealthLineRowView(line: line, palette: .popover, options: options, dismiss: dismiss, perform: perform)
        }
    }
}

/// Supplies the sidebar's hit testing, key navigation and colour roles to the C36 overflow disclosure.
package final class HealthPlateButton: StatusPlateButton, PointerHoverable {
    /// The hover follows the window's active-app hit test.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The window's pointing hand for enabled actions.
    package let pointerHand = PointerHand()

    /// The overflow disclosure on the given surface.
    package init(palette: HealthLinePalette) {
        super.init(hover: { Self.hoverInk(on: palette, in: DesignAppearance($0)) })
        keyboardNavigation = { [weak self] in
            guard let self else {
                return false
            }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self)
        pointerHover.install(on: self)
    }

    /// Feedback controls are assembled in code only.
    package required init?(coder: NSCoder) { nil }

    /// Forwards the current window hit to the shared button face.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// Resolves the surface's hover role before the kit applies the requested face.
    package static func hoverInk(on palette: HealthLinePalette, in appearance: DesignAppearance) -> NSColor {
        switch palette {
        case .listPane: FabricColor.resolved(.listHover, in: appearance).color
        case .mentions, .popover: FabricColor.resolved(.rowHover, in: appearance).color
        }
    }
}
