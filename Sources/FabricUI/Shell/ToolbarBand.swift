package import AppKit
internal import FabricStrings

/// The band's controls as Slack's title bar draws them (DESIGN.md 3.3.2): plain Back and Forward arrows (14 pt of ink,
/// as Slack's), the search field, a flat rounded field in `bandSearchFill` that starts where the conversation starts,
/// and Help, Slack's plain question mark in a circle at the band's trailing end. No Show Sidebar: Slack's title bar has
/// none (View › Show Sidebar and ⌃⌘S remain). Nothing in the band is glass.
///
/// The band is one toolbar item that fills the toolbar, so it places its parts in window coordinates: the search field
/// from the conversation's leading edge (`contentLeading`), or later when the list pane is too narrow for the arrows,
/// 28 pt high with 6 pt corners, half the room to the window's trailing edge (200 to 680 pt), as Slack's field on the
/// owner's capture (owner/02: 406 of 803 pt); Forward centred 25 pt before the field and Back 32 pt before Forward, as
/// Slack places its arrows before the field, Back never starting before x 84, clear of the traffic lights; Help
/// centred 21 pt before the window's trailing edge. In a right-to-left language every part takes the mirrored place,
/// measured from the trailing edge, and the arrows point the other way, so Back still points to where the person came
/// from. The band's empty part moves the window, as the title bar does.
///
/// ```swift
/// let band = ToolbarBandView()
/// band.contentLeading = 332
/// ```
package final class ToolbarBandView: NSView {
    /// The controls' height: Slack's 28 pt field and arrows.
    package static let controlHeight = FabricMetric[.toolbarItem]
    /// The least leading edge Back's 28 pt square takes in the window: clear of the traffic lights (the zoom button
    /// ends at x 72), where the list pane is too narrow for the arrows before the field.
    package static let arrowsFloor = FabricMetric[.bandArrowsFloor]
    /// Help's centre before the window's trailing edge (owner/02).
    package static let helpTrailing = FabricMetric[.bandHelpTrailing]
    /// Forward's centre before the field's leading edge.
    package static let forwardBeforeSearch = MetricToken.backForward.numbers[2]
    /// Back's centre before Forward's.
    package static let arrowPitch = MetricToken.backForward.numbers[1]
    /// The field's share of the room from its leading edge to the window's trailing edge: half, as Slack's on owner/02.
    package static let searchShare: CGFloat = 1 / 2
    /// The field's narrowest and widest.
    package static let searchWidths = MetricToken.searchFieldWidth.numbers[0]...MetricToken.searchFieldWidth.numbers[1]
    /// The search field's width while the suggestions panel of the owner's order holds it as its first row (DESIGN.md
    /// 3.6.8.2, Slack's field growing into its panel, `search/005` to `search/008`); nil for the band's own width. The field
    /// keeps its leading edge and never reaches past Help.
    package var expandedSearchWidth: CGFloat? {
        didSet {
            needsLayout = true
        }
    }
    /// The least room between the field's end and Help.
    package static let searchBeforeHelp: CGFloat = 8
    /// Help's glyph: Slack's question mark in a circle, 18 pt of ink as Slack's (owner/02).
    package static let helpGlyph = SymbolUse(.questionmarkCircle, 18)

    /// Back.
    package let back = BandGlyphButton(glyph: nil, label: L10n.toolbarBack())
    /// Forward.
    package let forward = BandGlyphButton(glyph: nil, label: L10n.toolbarForward())
    /// Help: opens Fabric Help, as Help › Fabric Help does.
    package let help = BandGlyphButton(glyph: FabricSymbol.image(ToolbarBandView.helpGlyph), label: L10n.menuFabricHelp())
    /// The search field: the band's own, or the one the window hands it (`SearchTokenField`, which draws the query's
    /// modifier clauses as tokens).
    package let searchField: BandSearchField
    /// The window x at which the conversation starts, measured from the window's leading edge: the list pane's
    /// trailing edge, or the rail's while the list pane is collapsed.
    package var contentLeading: CGFloat = 332 {
        didSet {
            if contentLeading != oldValue {
                needsLayout = true
            }
        }
    }
    /// The window's width, which the shell gives the band with the conversation's leading edge; until then the band's
    /// own trailing edge in the window stands for it.
    package var windowWidth: CGFloat = 0 {
        didSet {
            if windowWidth != oldValue {
                needsLayout = true
            }
        }
    }
    /// The layout direction the arrows were last drawn for.
    private var arrowsDirection: NSUserInterfaceLayoutDirection?

    /// An arrow as Slack's title bar draws it: 15.5 pt regular, 14 x 11.5 pt of ink (Slack's 14 x 12) with a 1.5 pt
    /// stroke.
    package static func arrow(_ name: SymbolName) -> SymbolUse {
        SymbolUse(name, 15.5)
    }

    /// An empty band showing `searchField`, by default a plain band field.
    package init(searchField: BandSearchField = BandSearchField()) {
        self.searchField = searchField
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.controlHeight))
        identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.band")
        back.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.back")
        forward.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.forward")
        help.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.help")
        setAccessibilityElement(false)
        back.action = FabricMenuAction.goBack.selector
        forward.action = FabricMenuAction.goForward.selector
        help.action = FabricMenuAction.showFabricHelp.selector
        for view in [back, forward, searchField, help] as [NSView] {
            addSubview(view)
        }
        pointArrows()
    }

    /// Bands are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The band asks for the controls' height and any width: the toolbar gives it the room it has.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.controlHeight)
    }

    /// The field's leading edge in the window, from the window's leading edge, for a conversation starting at
    /// `contentLeading`: there, or far enough on that Back starts at the arrows' floor.
    package static func searchLeading(contentLeading: CGFloat) -> CGFloat {
        let arrowsReach = forwardBeforeSearch + arrowPitch + controlHeight / 2
        return max(contentLeading, arrowsFloor + arrowsReach)
    }

    /// The field's width from `leading` in a window `windowWidth` wide, before Help and the band's own end trim it.
    package static func searchWidth(leading: CGFloat, windowWidth: CGFloat) -> CGFloat {
        min(max((windowWidth - leading) * searchShare, searchWidths.lowerBound), searchWidths.upperBound).rounded()
    }

    /// Told whenever the band moves into another view or window: the toolbar's item viewer then holds it.
    package var onMove: () -> Void = {}

    /// The band moved into a window.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMove()
    }

    /// The band moved into another view.
    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        onMove()
    }

    /// Places the parts at their window positions, measured from the window's leading edge, which is its right edge in
    /// a right-to-left language. When the toolbar gives the band less room than its window positions need (its item
    /// narrower, or starting later, than the window's width suggests), Help keeps the band's trailing end and the field
    /// keeps what room there is up to its 200 pt minimum: it ends 8 pt before Help and moves toward the leading edge as
    /// far as the arrows' floor allows, and the arrows move with it, so search never shrinks to nothing.
    override package func layout() {
        super.layout()
        pointArrows()
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let left = convert(CGPoint.zero, to: nil).x
        let windowWidth = windowWidth > 0 ? windowWidth : left + bounds.width
        // The band's leading edge, from the window's leading edge.
        let origin = rightToLeft ? windowWidth - (left + bounds.width) : left
        let height = Self.controlHeight
        let top = ((bounds.height - height) / 2).rounded()
        func local(_ windowX: CGFloat) -> CGFloat {
            (windowX - origin).rounded()
        }
        func place(_ view: NSView, at leading: CGFloat, width: CGFloat) {
            let x = rightToLeft ? bounds.width - leading - width : leading
            view.frame = CGRect(x: x.rounded(), y: top, width: max(width, 0), height: height)
        }
        let helpLeading = min(local(windowWidth - Self.helpTrailing - height / 2), bounds.width - height)
        place(help, at: helpLeading, width: height)
        let leading = Self.searchLeading(contentLeading: contentLeading)
        let end = helpLeading - Self.searchBeforeHelp
        let floor = local(Self.searchLeading(contentLeading: 0))
        var start = local(leading)
        var width = min(expandedSearchWidth ?? Self.searchWidth(leading: leading, windowWidth: windowWidth), end - start)
        let least = max(min(Self.searchWidths.lowerBound, end - floor), 0)
        if width < least {
            start = max(floor, end - least)
            width = end - start
        }
        let forwardCentre = start - Self.forwardBeforeSearch
        place(forward, at: forwardCentre - height / 2, width: height)
        place(back, at: forwardCentre - Self.arrowPitch - height / 2, width: height)
        place(searchField, at: start, width: width)
    }

    /// The direction changed: the arrows point the other way and the search field mirrors its parts.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            searchField.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// Back points to the leading edge and Forward to the trailing one: left and right, or right and left in a
    /// right-to-left language.
    private func pointArrows() {
        let direction = userInterfaceLayoutDirection
        guard direction != arrowsDirection else {
            return
        }
        arrowsDirection = direction
        let (backward, onward) = direction == .rightToLeft ? (SymbolName.arrowRight, SymbolName.arrowLeft) : (.arrowLeft, .arrowRight)
        back.image = FabricSymbol.image(Self.arrow(backward))
        forward.image = FabricSymbol.image(Self.arrow(onward))
        back.needsDisplay = true
        forward.needsDisplay = true
    }

    /// The band's empty part is the title bar's: a drag there moves the window, and the toolbar under it answers a
    /// double click as the person's setting says.
    override package var mouseDownCanMoveWindow: Bool {
        true
    }
}

/// A plain glyph button of the band (Slack's title-bar arrows and Help): no bezel and no glass, the glyph in
/// `railGlyph` centred in a 28 pt square at the size it was made, drawn at 42 percent while disabled.
package final class BandGlyphButton: KeyStopButton {
    /// A button showing the template image `glyph`, labelled `label`.
    package init(glyph: NSImage?, label: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = glyph
        toolTip = label
        setVoiceOverLabel(label)
        setButtonType(.momentaryChange)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn at 42 percent while there is nowhere to go.
    override package var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.42
        }
    }

    /// The glyph in `railGlyph`, centred: drawn here rather than by the cell, so it shows in an offscreen render as on
    /// screen.
    override package func draw(_ dirtyRect: NSRect) {
        guard let image else {
            return
        }
        var tinted = image
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tinted = BandSearchField.tinted(image, FabricColor.color(.railGlyph))
        }
        let size = tinted.size
        let rect = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: isHighlighted ? 0.7 : 1, respectFlipped: true, hints: nil)
    }
}

/// The band's search field (Slack's title-bar search, [C63]): a flat 28 pt field with 6 pt corners in
/// `bandSearchFill` over the band, the ink of a 13.5 pt `magnifyingglass` (13 pt square, as Slack's) 9 pt from its
/// leading edge and the placeholder's or query's ink 31.5 pt from it in 13 pt Lato, the placeholder in `railLabel`
/// and the query in `railGlyph`, as measured on shell/002. In a right-to-left language the field mirrors: the
/// magnifier 9 pt from its right edge, the text aligned to the right 31.5 pt from it, the clear button at its left end.
/// The focus ring follows the field's corners. `SearchTokenField` is the one subclass: the same field drawing the query's
/// modifier clauses as tokens.
package class BandSearchField: NSSearchField {
    /// The field's corner radius.
    package static let radius: CGFloat = 6
    /// The text cell's inset from the leading edge: the cell draws its text 2.5 pt further in, so the placeholder's ink
    /// starts 31.5 pt in.
    package static let textInset: CGFloat = 29
    /// The magnifier's image inset from the leading edge: the symbol's own 1.5 pt of padding puts its ink 9 pt in.
    package static let glyphInset: CGFloat = 7.5
    /// The magnifier.
    package static let glyph = SymbolUse(.magnifyingglass, 13.5)
    /// The clear button's cross: Slack's plain thin X (search/022, the gallery's search), about 10 pt of ink, not the
    /// system's dark filled circle.
    package static let clearGlyph = SymbolUse(.xmark, 12)

    /// `image` drawn in `colour` wherever it has ink: a template image, symbol or not, in one colour.
    package static func tinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.accessibilityDescription = image.accessibilityDescription
        return tinted
    }

    /// `image` in `colour` with the colour's alpha kept: the ink filled with the opaque colour, then drawn at the
    /// colour's alpha, so what is under the image shows through, as it does through Slack's cross on the band field.
    /// `tinted` mixes a translucent colour with the image's own ink instead, which turns translucent white into an
    /// opaque grey.
    package static func translucentTinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        let opaque = tinted(image, colour.withAlphaComponent(1))
        let alpha = colour.alphaComponent
        let shown = NSImage(size: image.size, flipped: false) { rect in
            opaque.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
        shown.accessibilityDescription = image.accessibilityDescription
        return shown
    }

    /// The placeholder, kept to draw in the field's colours.
    private var placeholder = ""

    /// Whether the field draws as the first row of the suggestions panel (DESIGN.md 3.6.8.2): no fill and no focus ring,
    /// the panel's surface behind it, the query in `bodyText`, the placeholder, magnifier and cross in `metaText`, as
    /// Slack's field reads once it has grown into its panel (`search/005`, `search/008`).
    package var drawsAsPanelRow = false {
        didSet {
            focusRingType = drawsAsPanelRow ? .none : .exterior
            applyColours()
        }
    }

    /// An empty field.
    package convenience init() {
        self.init(cell: BandSearchFieldCell(textCell: ""))
    }

    /// An empty field drawn by `searchCell`, the band's cell or a subclass of it.
    init(cell searchCell: BandSearchFieldCell) {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 28))
        cell = searchCell
        searchCell.field = self
        cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .exterior
        font = Self.font
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.search")
        applyColours()
    }

    /// Fields are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// 13 pt Lato regular.
    static var font: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// The placeholder string, drawn in `railLabel`.
    override package var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The opacity of the field's secondary marks in light, the scope words and the clear cross: Slack's are white at
    /// about 88 percent over its aubergine field (the gallery's search: the cross and the words peak at #E7DFEC and
    /// #EFE0F5 over #754776), never solid white.
    package static let secondaryOpacity: CGFloat = 0.88

    /// The ink of the field's secondary marks, the scope words and the clear cross, fixed for `appearance`: `railLabel`,
    /// light on the aubergine field in both appearances as Slack's is, slightly translucent in standard light as
    /// Slack's (`secondaryOpacity`); dark's `railLabel` is already #FBEFFF at 90 percent, and Increase Contrast keeps it
    /// solid.
    package static func secondaryInk(in appearance: DesignAppearance) -> NSColor {
        let label = FabricColor.resolved(.railLabel, in: appearance).color
        guard !appearance.isDark, !appearance.isHighContrast else {
            return label
        }
        return label.withAlphaComponent(label.alphaComponent * secondaryOpacity)
    }

    /// The clear button's ink: `secondaryInk`, fixed for the field's appearance and drawn with its alpha
    /// (`translucentTinted`), so the cross is light on the aubergine field in both appearances and lets the field show
    /// through as Slack's does (the system's cross follows the window's light appearance and drew dark on the band).
    package private(set) var clearInk: NSColor = .clear

    /// The direction changed: the magnifier, the text and the clear button take the mirrored places.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            applyColours()
        }
    }

    /// The query's and the placeholder's alignment: the field's leading edge, the right one in a right-to-left
    /// language.
    package var textAlignment: NSTextAlignment {
        userInterfaceLayoutDirection == .rightToLeft ? .right : .natural
    }

    /// The query and placeholder colours in the field's appearance, aligned to its leading edge, and the clear button's
    /// cross in the secondary ink.
    private func applyColours() {
        alignment = textAlignment
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = textAlignment
        let row = drawsAsPanelRow
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let query = row ? FabricColor.color(.bodyText) : FabricColor.color(.railGlyph)
            let hint = row ? FabricColor.color(.metaText) : FabricColor.color(.railLabel)
            textColor = query
            placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: Self.font, .foregroundColor: hint, .paragraphStyle: paragraph])
        }
        clearInk = row ? FabricColor.resolved(.metaText, in: DesignAppearance(effectiveAppearance)).color : Self.secondaryInk(in: DesignAppearance(effectiveAppearance))
        if let clear = (cell as? NSSearchFieldCell)?.cancelButtonCell, let symbol = FabricSymbol.image(Self.clearGlyph) {
            clear.image = Self.translucentTinted(symbol, clearInk)
            clear.alternateImage = Self.translucentTinted(symbol, clearInk.withAlphaComponent(0.7))
            clear.imageScaling = .scaleNone
        }
        needsDisplay = true
    }

    /// The fill and the glyph, then the text over them.
    override package func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if !drawsAsPanelRow {
                FabricColor.color(.bandSearchFill).setFill()
                shape.fill()
            }
            if let symbol = FabricSymbol.image(Self.glyph) {
                let ink = drawsAsPanelRow ? FabricColor.color(.metaText) : FabricColor.color(.railLabel)
                let glyph = Self.tinted(symbol, ink)
                glyph.draw(in: glyphRect(of: glyph.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        super.draw(dirtyRect)
    }

    /// Where the magnifier's image of `size` is drawn: `glyphInset` from the field's leading edge, centred on its height.
    package func glyphRect(of size: CGSize) -> CGRect {
        LayoutMirror(self)(CGRect(x: Self.glyphInset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height))
    }

    /// The focus ring hugs the rounded field.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

/// The band field's cell: no search button (the field draws its glyph), the text 31 pt in and centred on the field's
/// height, the cancel button at the trailing end, each measured from the field's leading edge, which is its right edge
/// in a right-to-left language. The typed query is edited in the same rect the placeholder is drawn in: the unbezelled
/// field hands its editor the whole field, so the cell places the editor itself. `SearchTokenFieldCell` is its one
/// subclass.
class BandSearchFieldCell: AccessibleSearchFieldCell {
    /// The mirror of `rect` in the cell's layout direction, which the field gives it.
    private func mirror(in rect: NSRect) -> LayoutMirror {
        LayoutMirror(minX: rect.minX, maxX: rect.maxX, direction: userInterfaceLayoutDirection)
    }

    /// The text between the glyph and the cancel button, one line high and centred.
    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        let font = font ?? BandSearchField.font
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        let width = max(rect.width - BandSearchField.textInset - Self.cancelReach - 4, 0)
        return mirror(in: rect)(NSRect(x: rect.minX + BandSearchField.textInset, y: rect.minY + ((rect.height - line) / 2).rounded(), width: width, height: line))
    }

    /// How far the cancel button reaches in from the field's trailing edge: 6 pt and its 16 pt.
    static let cancelReach: CGFloat = 22

    /// The editor of a click into the field sits where the placeholder is drawn.
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: editingRect(in: controlView), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    /// The editor of focus moved into the field (⌘F, Tab) sits where the placeholder is drawn.
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: editingRect(in: controlView), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    /// The text rect of the field's bounds, whatever frame AppKit proposed (the field's bounds, or the text rect
    /// already), so the editor takes the text rect exactly once.
    private func editingRect(in controlView: NSView) -> NSRect {
        searchTextRect(forBounds: controlView.bounds)
    }

    /// No search button: the field draws the glyph.
    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    /// The cancel button, 16 pt, 6 pt from the trailing edge.
    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        mirror(in: rect)(NSRect(x: rect.maxX - Self.cancelReach, y: rect.minY + ((rect.height - 16) / 2).rounded(), width: 16, height: 16))
    }
}
