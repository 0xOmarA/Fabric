package import AppKit
internal import FabricComponents

/// A link atop the Home list to one of the account's pages (DESIGN.md 3.4.3), Slack's Threads, Drafts & sent and
/// Directories over its divider (the reference Slack, 2026-12-05): a compact row's 28 pt line with Slack's 16 pt icon
/// where a section heading's icon sits and the page's name where a heading's name starts, in the rows' 15 pt Regular
/// `listText`. Under the pointer it takes the rows' `listHover` pill; while its page shows, the selected pill
/// (`listSelected`, its words and icon in `listSelectedText`; `listSelectedInactive` while the window is not key), as
/// Slack marks the link to the page it shows; while it holds the keyboard cursor, the rows' ring. A click, Return on it
/// and VoiceOver's press open its page (`onPress`).
package final class SidebarLinkRowView: NSTableRowView, HoverLook {
    /// The reuse identifier of link rows.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.link")

    /// The page's name.
    private let label = RowLabel()
    /// The link shown.
    package private(set) var link: SidebarLink?
    /// The list size.
    private var listSize = ListSize.medium
    /// Whether the pointer is over the row.
    package private(set) var hovered = false
    /// Whether the row holds the list's keyboard cursor (C34: the rows' ring).
    package var keyboardFocused = false {
        didSet { if keyboardFocused != oldValue { needsDisplay = true } }
    }
    /// Whether the link's page shows, which draws the selected pill.
    package var current = false {
        didSet { if current != oldValue { restyle() } }
    }
    /// Whether the window is key: the selected pill recedes while it is not.
    package var windowKey = WindowKeyState.key {
        didSet { if windowKey != oldValue { restyle() } }
    }
    /// Opens the link's page, for a click, Return or VoiceOver's press; answers whether it opened.
    package var onPress: () -> Bool = { false }
    /// The element VoiceOver reads and presses for the row: a button named for the page, whose press opens it.
    package let pressTarget = RowPressTarget()

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(label)
        identifier = Self.reuseIdentifier
        pressTarget.install(in: self)
        pressTarget.role = .button
        pressTarget.read = { [weak self] in self?.link?.title }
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

    /// The icon's box: Slack's 16 pt, centred where a section heading centres its icon and on the row's middle.
    package var iconFrame: NSRect {
        let side = SlackGlyph.linkSize.width * SlackGlyph.sectionIconScale
        let frame = NSRect(
            x: FabricMetric[.listChevronCentre] - side / 2, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        return LayoutMirror(self)(frame)
    }

    /// The colour of the icon and the words: the selected pill's ink while the page shows, the rows' otherwise.
    package var ink: NSColor {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let role: ThemeColourRole = current ? (windowKey == .key ? .listSelectedText : .listSelectedInactiveText) : .listText
        return FabricColor.resolved(role, in: appearance).color
    }

    /// Whether the row draws its hover pill (tests read it back): under the pointer, unless its page shows.
    package var showsHover: Bool {
        hovered && !current
    }

    /// Shows `link`.
    package func configure(_ link: SidebarLink, listSize: ListSize = .medium) {
        self.link = link
        self.listSize = listSize
        label.stringValue = link.title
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
        label.font = FabricFont.font(.listRow, list: listSize)
        label.textColor = ink
        needsLayout = true
        needsDisplay = true
    }

    /// The row's pill and focus ring: a compact conversation row's.
    private var plate: SidebarRowPlate {
        SidebarRowPlate(.compactConversation, in: bounds, metrics: SidebarRowMetrics.plate)
    }

    /// Frames the words where a section heading's name starts, from the leading edge.
    package override func layout() {
        super.layout()
        label.sizeToFit()
        let x = FabricMetric[.listSectionLabel] - SidebarRowMetrics.labelPadding
        let end = bounds.width - FabricMetric[.listTrailingInset]
        label.frame = NSRect(
            x: x, y: ((bounds.height - label.frame.height) / 2).rounded(), width: min(label.frame.width, max(end - x, 0)),
            height: label.frame.height)
        LayoutMirror(self).apply(to: [label])
    }

    /// The selected pill while the page shows, else the hover pill under the pointer; the keyboard's ring over either.
    package override func drawBackground(in dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        if current {
            plate.drawFill(FabricColor.resolved(windowKey == .key ? .listSelected : .listSelectedInactive, in: appearance).color)
        } else if hovered {
            plate.drawFill(FabricColor.resolved(.listHover, in: appearance).color)
        }
        if keyboardFocused {
            plate.drawFocus(current ? ink : FabricColor.resolved(.listFocusRing, in: appearance).color)
        }
    }

    /// The icon, over the pill.
    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let link, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        ink.setFill()
        ink.setStroke()
        link.glyph.draw(in: context, rect: iconFrame)
    }

    /// The table never selects the row.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// No separators.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// Re-resolves the colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The direction changed: the icon and the words take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Forgets the row before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        link = nil
        hovered = false
        keyboardFocused = false
        current = false
        onPress = { false }
    }
}
