package import AppKit
internal import FabricComponents
internal import FabricStrings

/// The row that ends the sidebar's expanded Rooms section (DESIGN.md 3.4.3), Slack's Add channels at the end of its
/// Channels (the reference Slack, 2026-12-05): a compact row's line with a 16 pt tile with 4 pt corners in the glyph
/// column, filled as the sidebar's find field is (`listField`, Slack's `rgba(16, 18, 20, 0.6)` in dark), Slack's 8.4 pt +
/// in `listText` at its centre, and "Add rooms" in the rows' 15 pt Regular `listText` where their names start. Under the
/// pointer it takes the rows' `listHover` pill, but not while its menu shows, and while it holds the keyboard cursor the
/// rows' ring. A click, Return on it and VoiceOver's press open its menu (`onPress`), which the list shows under the
/// row's pill (`menuAnchor`), as Slack opens Add channels' menu.
package final class SidebarAddRowView: NSTableRowView, HoverLook {
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { restyle() } }
    }
    /// The reuse identifier of Add rows.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.add")

    /// The tile and its +.
    private let tile = SidebarAddTile()
    /// The row's words.
    private let label = RowLabel()
    /// The row's pill, which the hover fills, as a view for the menu to open under.
    package let menuAnchor = SidebarAddAnchor()
    /// The section the row adds rooms to.
    package private(set) var section: SidebarSectionID?
    /// The list size.
    private var listSize = ListSize.medium
    /// Whether the pointer is over the row.
    package private(set) var hovered = false
    /// Whether the row holds the list's keyboard cursor (C34: the rows' `listFocusRing` ring).
    package var keyboardFocused = false {
        didSet { if keyboardFocused != oldValue { needsDisplay = true } }
    }
    /// Whether the row's menu shows: the row draws no hover pill meanwhile, as Slack's menu covers its Add channels row
    /// from the pointer until it closes.
    package var menuShown = false {
        didSet { if menuShown != oldValue { needsDisplay = true } }
    }
    /// Whether the row draws its hover pill (tests read it back).
    package var showsHover: Bool {
        hovered && !menuShown
    }
    /// Opens the row's menu, for a click, Return or VoiceOver's press; answers whether it opened.
    package var onPress: () -> Bool = { false }
    /// The element VoiceOver reads and presses for the row: a button named for it, whose press opens the menu.
    package let pressTarget = RowPressTarget()

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for part in [menuAnchor, tile, label] as [NSView] {
            addSubview(part)
        }
        label.stringValue = L10n.sidebarAddRooms()
        identifier = Self.reuseIdentifier
        pressTarget.install(in: self)
        pressTarget.role = .button
        pressTarget.read = { L10n.sidebarAddRooms() }
        pressTarget.focused = { [weak self] in self?.keyboardFocused ?? false }
        pressTarget.press = { [weak self] in self?.onPress() ?? false }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The words as drawn (tests read them back).
    package var title: String {
        label.stringValue
    }

    /// The words' frame as laid out (tests read it back).
    package var titleFrame: NSRect {
        label.frame
    }

    /// The words' font and colour as drawn (tests read them back).
    package var titleStyle: (font: NSFont?, colour: NSColor?) {
        (label.font, label.textColor)
    }

    /// The tile's frame as laid out (tests read it back).
    package var tileFrame: NSRect {
        tile.frame
    }

    /// The tile's fill and its +'s ink as drawn (tests read them back).
    package var tileColours: (fill: NSColor?, ink: NSColor?) {
        (tile.fill, tile.ink)
    }

    /// Shows the Add row of `section`.
    package func configure(_ section: SidebarSectionID, listSize: ListSize = .medium) {
        self.section = section
        self.listSize = listSize
        restyle()
    }

    /// Shows or drops the hover pill; the room list's one tracker decides which row has it (`HoverTracker`).
    package func showHover(_ hovered: Bool) {
        guard hovered != self.hovered else {
            return
        }
        self.hovered = hovered
        needsDisplay = true
    }

    /// Applies the font and the colours.
    private func restyle() {
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        let ink = sidebarPalette.color(.listText, in: appearance)
        label.font = FabricFont.font(.listRow, list: listSize)
        label.textColor = ink
        tile.fill = sidebarPalette.color(.listField, in: appearance)
        tile.ink = ink
        needsLayout = true
        needsDisplay = true
    }

    /// The row's pill and focus ring: a compact conversation row's.
    private var plate: SidebarRowPlate {
        SidebarRowPlate(.compactConversation, in: bounds, metrics: SidebarRowMetrics.plate)
    }

    /// Frames the tile in the glyph column, as a compact row frames its glyph (from x 24 in a narrow pane), and the
    /// words where a compact row's name starts, from the leading edge.
    package override func layout() {
        super.layout()
        let height = bounds.height
        let column = MetricToken.listGlyphColumn.numbers
        let side = SidebarRowMetrics.addTile
        let columnStart = column[0] - RoomListRowView.narrowShift(rowWidth: bounds.width)
        tile.frame = NSRect(x: columnStart + (column[1] - column[0] - side) / 2, y: ((height - side) / 2).rounded(), width: side, height: side)
        label.sizeToFit()
        let x = RoomListRowView.compactNameX(rowWidth: bounds.width)
        let end = bounds.width - FabricMetric[.listTrailingInset]
        label.frame = NSRect(
            x: x, y: ((height - label.frame.height) / 2).rounded(), width: min(label.frame.width, max(end - x, 0)), height: label.frame.height)
        menuAnchor.frame = plate.fillRect
        LayoutMirror(self).apply(to: [tile, label])
    }

    /// The hover pill, and the keyboard's ring over it.
    package override func drawBackground(in dirtyRect: NSRect) {
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        if showsHover {
            plate.drawFill(sidebarPalette.color(.listHover, in: appearance))
        }
        if keyboardFocused {
            plate.drawFocus(sidebarPalette.color(.listFocusRing, in: appearance))
        }
    }

    /// The row is never selected.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// No separators.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// Re-resolves the colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The direction changed: the tile and the words take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsLayout = true
        }
    }

    /// Forgets the row before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        section = nil
        hovered = false
        keyboardFocused = false
        menuShown = false
        onPress = { false }
    }
}

/// The Add rooms row's tile: a rounded square in `fill` with Slack's + in `ink` at its centre.
final class SidebarAddTile: NSView {
    /// The square's fill.
    var fill: NSColor? {
        didSet { needsDisplay = true }
    }
    /// The +'s ink.
    var ink: NSColor? {
        didSet { needsDisplay = true }
    }

    /// An empty tile.
    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the glyphs are drawn.
    override var isFlipped: Bool {
        true
    }

    /// Clicks reach the row.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The square, then the + centred on it.
    override func draw(_ dirtyRect: NSRect) {
        guard let fill, let ink, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: SidebarRowMetrics.addTileRadius, yRadius: SidebarRowMetrics.addTileRadius).fill()
        ink.setFill()
        ink.setStroke()
        let glyph = SlackGlyph.addPlus.size
        SlackGlyph.addPlus.draw(
            in: context, rect: CGRect(x: (bounds.width - glyph.width) / 2, y: (bounds.height - glyph.height) / 2, width: glyph.width, height: glyph.height))
    }
}

/// The Add row's pill as a view, which draws nothing and takes no click: the place its menu opens under.
package final class SidebarAddAnchor: NSView {
    /// An empty anchor.
    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Clicks reach the row.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
