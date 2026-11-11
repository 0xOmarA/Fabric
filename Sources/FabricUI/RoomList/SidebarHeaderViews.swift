package import AppKit
internal import FabricStrings

/// A section header row of the list pane ([C33 Section header], DESIGN.md 3.4.3), Slack's: 28 pt, with 10 pt of space
/// above every section but the first. In dark, as the owner's dark capture (owner-02): Slack's filled caret (pointing
/// down, right when collapsed) centred on the rows' glyph column at x 30, then the name in 15 pt Regular `listText` at
/// x 48, on the rows' names; a collapsed section that holds an unread row reads Bold in `listTextUnread`. In light, as the
/// owner's light capture (owner-01): the name in 15 pt Bold `listTextUnread` from x 20, flush with the rows' glyph
/// column, and no caret at rest; the caret shows centred at x 13, before the name, while the header is hovered or holds
/// the keyboard cursor, as Slack's hovered header shows its triangle (sidebar/059), and always on a collapsed section, so
/// its state still reads. A click anywhere on it collapses or expands the section; it has no menu. In a right-to-left
/// language both are measured from the right edge and a collapsed section's caret points left, toward the name.
package final class SidebarSectionHeaderView: NSTableRowView {
    /// The disclosure caret.
    private let chevron = SectionCaretView()
    /// The name.
    private let label = RowLabel()
    /// The header shown.
    package private(set) var header: SidebarHeader?
    /// Collapses or expands the section: VoiceOver's press on the header (3.4.10), as a click on it does.
    package var onToggle: (SidebarSectionID) -> Void = { _ in }
    /// The list size.
    private var listSize = ListSize.medium
    /// Whether the pointer is over the header.
    private var hovered = false
    /// Whether the header holds the list's keyboard cursor (C33: the focus ring on the pill).
    package var keyboardFocused = false {
        didSet {
            if keyboardFocused != oldValue {
                restyle()
            }
        }
    }
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// The caret and the name, mirrored in a right-to-left language.
    private var mirrored = MirroredParts()

    /// The reuse identifier of section headers.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.section")

    /// An empty header.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(chevron)
        addSubview(label)
        identifier = Self.reuseIdentifier
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The height of a header row: 28 pt, plus the 10 pt gap above every section but the first.
    nonisolated package static func height(first: Bool, listSize: ListSize = .medium) -> CGFloat {
        FabricMetric.listRowPitch(listSize) + (first ? 0 : FabricMetric[.listSectionGap])
    }

    /// The name as drawn (tests read it back).
    package var title: String {
        label.stringValue
    }

    /// The caret's frame as laid out (tests read it back).
    package var chevronFrame: NSRect {
        chevron.frame
    }

    /// The name's frame as laid out (tests read it back).
    package var titleFrame: NSRect {
        label.frame
    }

    /// Whether the caret points toward the name, for a collapsed section (tests read it back).
    package var caretPointsAhead: Bool {
        chevron.pointsAhead
    }

    /// Whether the caret shows (tests read it back).
    package var caretShown: Bool {
        !chevron.isHidden
    }

    /// The name's font as drawn (tests read it back).
    package var titleFont: NSFont? {
        label.font
    }

    /// The name's colour as drawn (tests read it back).
    package var titleColor: NSColor? {
        label.textColor
    }

    /// Shows `header`.
    package func configure(_ header: SidebarHeader, listSize: ListSize = .medium) {
        self.header = header
        self.listSize = listSize
        label.stringValue = header.section.title
        restyle()
    }

    /// Applies the symbols, font and colours.
    private func restyle() {
        guard let header else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let light = !appearance.isDark
        let bold = light || (header.collapsed && header.unread)
        let colour = FabricColor.resolved(bold ? .listTextUnread : .listText, in: appearance).color
        chevron.pointsAhead = header.collapsed
        chevron.colour = colour
        chevron.isHidden = light && !header.collapsed && !hovered && !keyboardFocused
        label.font = FabricFont.font(bold ? .listSection : .listRow, list: listSize)
        label.textColor = colour
        setAccessibilityLabel(
            header.collapsed
                ? L10n.a11yListSectionCollapsed(section: header.section.title, count: header.count)
                : L10n.a11yListSectionExpanded(section: header.section.title, count: header.count))
        setAccessibilityExpanded(!header.collapsed)
        needsLayout = true
        needsDisplay = true
    }

    /// The direction changed: the caret and the name take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            chevron.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// Frames the caret and the name in the bottom 28 pt, from the leading edge.
    package override func layout() {
        super.layout()
        guard let header else {
            return
        }
        mirrored.begin([chevron, label])
        defer { mirrored.end([chevron, label], LayoutMirror(self)) }
        let gap = header.first ? 0 : FabricMetric[.listSectionGap]
        let pitch = bounds.height - gap
        let centreY = gap + pitch / 2
        let side = SectionCaretView.side
        let light = !DesignAppearance(effectiveAppearance, contrast: .standard).isDark
        let caretCentre = light ? Self.lightCaretCentre : FabricMetric[.listChevronCentre]
        chevron.frame = NSRect(x: caretCentre - side / 2, y: (centreY - side / 2).rounded(), width: side, height: side)
        let x = (light ? Self.lightLabel : FabricMetric[.listSectionLabel]) - Self.labelPadding
        label.sizeToFit()
        label.frame = NSRect(
            x: x, y: (centreY - label.frame.height / 2).rounded(), width: min(label.frame.width, max(bounds.width - x - FabricMetric[.listTrailingInset], 0)),
            height: label.frame.height)
    }

    /// The hover pill behind the header's line, and the focus ring on it while the header holds the keyboard cursor.
    package override func drawBackground(in dirtyRect: NSRect) {
        guard hovered || keyboardFocused, let header else {
            return
        }
        let gap = header.first ? 0 : FabricMetric[.listSectionGap]
        let inset = FabricMetric[.listRowInset]
        let rect = NSRect(x: inset, y: gap, width: max(bounds.width - 2 * inset, 0), height: max(bounds.height - gap, 0))
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let pill = NSBezierPath(roundedRect: rect, xRadius: RoomListRowView.pillRadius(.compact), yRadius: RoomListRowView.pillRadius(.compact))
        if hovered {
            FabricColor.resolved(.listHover, in: appearance).color.setFill()
            pill.fill()
        }
        if keyboardFocused {
            FabricColor.resolved(.focusRing, in: appearance).color.setStroke()
            pill.lineWidth = 2
            pill.stroke()
        }
    }

    /// Headers never draw a selection.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// No separators.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// Tracks the pointer for the hover pill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered the header.
    package override func mouseEntered(with event: NSEvent) {
        hovered = true
        restyle()
    }

    /// The pointer left the header.
    package override func mouseExited(with event: NSEvent) {
        hovered = false
        restyle()
    }

    /// The header is VoiceOver's focus while it holds the list's keyboard cursor.
    package override func isAccessibilityFocused() -> Bool {
        keyboardFocused
    }

    /// VoiceOver's press collapses or expands the section.
    package override func accessibilityPerformPress() -> Bool {
        guard let header else {
            return false
        }
        onToggle(header.section)
        return true
    }

    /// Forgets the header before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        header = nil
        hovered = false
        keyboardFocused = false
        onToggle = { _ in }
    }

    /// The padding a label's cell keeps before its text, so the text itself starts at `listSectionLabel`.
    private static let labelPadding: CGFloat = 2

    /// In light, the name's leading edge: the rows' glyph column (owner-01: section names start where the rows' avatars
    /// do).
    static var lightLabel: CGFloat {
        MetricToken.listGlyphColumn.numbers[0]
    }

    /// In light, the caret's centre while it shows: in the 12 pt between the hover pill's edge and the name, as Slack's
    /// hovered header draws its triangle one column before the name (sidebar/059).
    static var lightCaretCentre: CGFloat {
        (FabricMetric[.listRowInset] + lightLabel) / 2 - 1
    }
}

/// Slack's section caret: a filled triangle 7 pt wide and 4.5 pt deep pointing down, or the same pointing toward the
/// name for a collapsed section (right, or left in a right-to-left language), centred in a 10 pt square, in the section
/// name's colour.
final class SectionCaretView: NSView {
    /// The square the caret is centred in.
    static let side: CGFloat = 10
    /// Whether the caret points toward the name (a collapsed section).
    var pointsAhead = false {
        didSet { needsDisplay = true }
    }
    /// The direction changed: a collapsed caret points the other way.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }
    /// The caret's colour, the section name's; nothing is drawn before the header gives it.
    var colour: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A caret pointing down.
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Clicks reach the header.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The triangle.
    override func draw(_ dirtyRect: NSRect) {
        guard let colour else {
            return
        }
        let mid = NSPoint(x: bounds.midX, y: bounds.midY)
        let half: CGFloat = 3.5
        let depth: CGFloat = 4.5
        let path = NSBezierPath()
        if pointsAhead {
            let ahead: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            path.move(to: NSPoint(x: mid.x - ahead * depth / 2, y: mid.y - half))
            path.line(to: NSPoint(x: mid.x + ahead * depth / 2, y: mid.y))
            path.line(to: NSPoint(x: mid.x - ahead * depth / 2, y: mid.y + half))
        } else {
            path.move(to: NSPoint(x: mid.x - half, y: mid.y - depth / 2))
            path.line(to: NSPoint(x: mid.x + half, y: mid.y - depth / 2))
            path.line(to: NSPoint(x: mid.x, y: mid.y + depth / 2))
        }
        path.close()
        colour.setFill()
        path.fill()
    }
}

/// The list header ([C32 List header], DESIGN.md 3.4.2, 3.5.5): the scope's name in 18 pt Black `listTextUnread` 20 pt
/// from the pane's leading edge, as Slack's workspace name: in the whole account the account's server (Slack's
/// workspace) and in a space the space's name, each with Slack's thin chevron 9 pt after it, the name and chevron one
/// button that opens the account menu or the space menu; a space's topic under it; in the DMs view the view's name with
/// no chevron and the Unread switch with its label on its line, trailing (the name truncates before the label goes, as
/// Slack's header name truncates); and Filter and New Message trailing, 26 x 24 pt plain symbols in `listText`, 4 pt
/// apart, 12 pt from the trailing edge, centred on the name row, with `listHover` fills on hover.
/// While a filter is on, Filter shows `line.3.horizontal.decrease.circle.fill` in `listTextUnread` and its tooltip and
/// label name the filter, so the state is a shape as well as a fill.
package final class ListHeaderView: NSView {
    /// In the whole account and in a space, the button the name and its chevron make, which opens the account menu or the
    /// space menu (C32).
    package let scopeButton = ListScopeButton()
    /// The scope menu's chevron after the name; clicks pass through it to the button below.
    private let chevron = ClickThroughImageView()
    /// The scope's name.
    private let name = RowLabel()
    /// A space's topic.
    private let topic = RowLabel()
    /// The Filter button.
    package let filter = ListHeaderButton()
    /// The New Message button.
    package let newMessage = ListHeaderButton()
    /// The DMs view's Unread switch (3.5.5), bound to the window's Unread filter: Slack's own switch.
    package let unreadSwitch = ListSwitch()
    /// The switch's label.
    private let switchLabel = RowLabel()
    /// What the header shows.
    package private(set) var content = ListHeaderContent(title: "", topic: nil, filter: nil)
    /// The parts mirrored in a right-to-left language.
    private var mirrored = MirroredParts()

    /// Whether the DMs view's Unread switch shows (tests read it back).
    package var unreadSwitchShown: Bool {
        !unreadSwitch.isHidden
    }

    /// An empty header.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [scopeButton, name, chevron, topic, filter, newMessage, switchLabel, unreadSwitch] as [NSView] {
            addSubview(view)
        }
        scopeButton.isHidden = true
        chevron.isHidden = true
        name.passesClicks = true
        chevron.hideFromVoiceOver()
        unreadSwitch.setVoiceOverLabel(L10n.a11yUnreadOnly())
        unreadSwitch.toolTip = L10n.menuUnreadFilter()
        switchLabel.stringValue = L10n.menuUnreadFilter()
        name.setVoiceOverElement(true)
        name.setAccessibilityRole(.staticText)
        topic.setVoiceOverElement(true)
        newMessage.symbol = .squareAndPencil
        newMessage.toolTip = L10n.menuNewMessage()
        newMessage.setVoiceOverLabel(L10n.menuNewMessage())
        restyle()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The header's height: 62 pt with a space's topic on a second line, 46 pt without (the DMs view's Unread switch
    /// sits on the title's line).
    package var height: CGFloat {
        let heights = MetricToken.listHeader.numbers
        return content.topic == nil ? heights[1] : heights[0]
    }

    /// Whether the title was cut short to leave room for the controls (tests read it back).
    package private(set) var titleTruncated = false

    /// Whether the DMs view's Unread switch shows its label (tests read it back).
    package var switchLabelShown: Bool {
        !switchLabel.isHidden
    }

    /// The font of the Unread switch's label (tests read it back).
    package var switchLabelFont: NSFont? {
        switchLabel.font
    }

    /// Whether the space menu's chevron shows after the name (tests read it back).
    package var chevronShown: Bool {
        !chevron.isHidden
    }

    /// The chevron's frame as laid out (tests read it back).
    package var chevronFrame: NSRect {
        chevron.frame
    }


    /// The name as drawn (tests read it back).
    package var title: String {
        name.stringValue
    }

    /// The topic as drawn, if any (tests read it back).
    package var topicText: String? {
        topic.isHidden ? nil : topic.stringValue
    }

    /// The name's frame as laid out (tests read it back).
    package var titleFrame: NSRect {
        name.frame
    }

    /// Shows `content`.
    package func show(_ content: ListHeaderContent) {
        self.content = content
        name.stringValue = content.title
        scopeButton.isHidden = content.kind == .directMessages
        chevron.isHidden = scopeButton.isHidden
        name.setVoiceOverElement(scopeButton.isHidden)
        scopeButton.setAccessibilityLabel(content.kind == .space ? L10n.a11ySpaceMenu(space: content.title) : content.title)
        topic.stringValue = content.topic ?? ""
        topic.isHidden = content.topic == nil
        filter.isHidden = content.kind == .directMessages
        unreadSwitch.isHidden = content.kind != .directMessages
        switchLabel.isHidden = unreadSwitch.isHidden
        unreadSwitch.state = content.unread ? .on : .off
        filter.symbol = content.filter == nil ? .line3HorizontalDecrease : .line3HorizontalDecreaseCircleFill
        filter.emphasised = content.filter != nil
        let label = content.filter.map { L10n.listFilterOn(filter: $0) } ?? L10n.listFilter()
        filter.toolTip = label
        filter.setVoiceOverLabel(label)
        restyle()
    }

    /// Applies fonts and colours.
    private func restyle() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        name.attributedStringValue = NSAttributedString(
            string: content.title,
            attributes: FabricFont.attributes(.listScopeName).merging([.foregroundColor: FabricColor.resolved(.listTextUnread, in: appearance).color]) { _, new in new })
        topic.font = FabricFont.font(.listScopeTopic)
        topic.textColor = FabricColor.resolved(.listMeta, in: appearance).color
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10, .medium))
        chevron.contentTintColor = FabricColor.resolved(.listTextUnread, in: appearance).color
        switchLabel.font = FabricFont.font(.listSwitchLabel)
        switchLabel.textColor = FabricColor.resolved(.listText, in: appearance).color
        needsLayout = true
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The scope menu's chevron after the name's label: 9 pt after its text, as Slack's workspace chevron.
    private static let chevronGap: CGFloat = 7

    /// The gap between the Unread switch's label and the switch (Slack's, sidebar/011).
    static let labelToSwitch: CGFloat = 7
    /// The gap between the Unread switch and the buttons after it (Slack's, sidebar/011).
    static let switchToButtons: CGFloat = 12

    /// The parts the header places, each measured from its leading edge.
    private var parts: [NSView] {
        [scopeButton, chevron, name, topic, filter, newMessage, switchLabel, unreadSwitch]
    }

    /// The direction changed: the parts take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsLayout = true
        }
    }

    /// Frames the name, the topic and the buttons from the leading edge, which is the right edge in a right-to-left
    /// language (DESIGN.md 3.0): there the name and its chevron start at the right and Filter and New Message end at the
    /// left.
    package override func layout() {
        super.layout()
        mirrored.begin(parts)
        defer { mirrored.end(parts, LayoutMirror(self)) }
        let leading = FabricMetric[.listHeaderLeading]
        let button = MetricToken.listHeaderButton.numbers
        let baseline = FabricMetric[.listTitleBaseline]
        name.sizeToFit()
        let font = FabricFont.font(.listScopeName)
        let nameTop = (baseline - font.ascender).rounded()
        let nameCentre = nameTop + name.frame.height / 2
        var x = bounds.width - FabricMetric[.listHeaderTrailing]
        var controls = x
        for view in [newMessage, filter] where !view.isHidden {
            view.frame = NSRect(x: x - button[0], y: (nameCentre - button[1] / 2).rounded(), width: button[0], height: button[1])
            controls = view.frame.minX
            x = controls - 4
        }
        let chevronSide: CGFloat = chevron.isHidden ? 0 : Self.chevronGap + (chevron.image?.size.width ?? 0)
        let titleEnd = leading + name.frame.width + chevronSide + 8
        if !unreadSwitch.isHidden {
            // The DMs view's switch sits on the title's line before New Message with its label before it, as Slack's
            // "Unreads" switch (sidebar/011: the label 7 pt before the switch, the switch 12 pt before the buttons); the
            // title truncates before the label goes.
            let size = ListSwitch.size
            x -= Self.switchToButtons - 4
            unreadSwitch.frame = NSRect(x: x - size.width, y: (nameCentre - size.height / 2).rounded(), width: size.width, height: size.height)
            switchLabel.sizeToFit()
            let labelStart = unreadSwitch.frame.minX - Self.labelToSwitch - (switchLabel.frame.width - 2)
            switchLabel.frame.origin = NSPoint(x: labelStart, y: (nameCentre - switchLabel.frame.height / 2).rounded())
            switchLabel.isHidden = false
            controls = labelStart
        }
        titleTruncated = titleEnd > controls
        let nameWidth = min(name.frame.width, max(controls - 8 - leading - chevronSide, 0))
        // The name's text starts at `listHeaderLeading` (Slack's 20), the label's 2 pt cell padding before it.
        name.frame = NSRect(x: leading - 2, y: nameTop, width: nameWidth, height: name.frame.height)
        if !chevron.isHidden, let image = chevron.image {
            chevron.frame = NSRect(
                x: name.frame.maxX + Self.chevronGap, y: (nameCentre - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height)
            let padding: CGFloat = 4
            scopeButton.frame = NSRect(
                x: leading - padding, y: (nameCentre - button[1] / 2).rounded(), width: chevron.frame.maxX + padding - (leading - padding),
                height: button[1])
        }
        topic.sizeToFit()
        let topicFont = FabricFont.font(.listScopeTopic)
        topic.frame = NSRect(
            x: leading - 2, y: (baseline + 20 - topicFont.ascender).rounded(), width: min(topic.frame.width, max(bounds.width - leading - 12, 0)),
            height: topic.frame.height)
    }
}

/// The rule under the Home list's header (C32), Slack's line under its workspace name (owner-02: a 1 pt line 57 pt
/// below the pane's top, 7 pt under a 50 pt header, inset 8 pt from both sides of the pane, about white 18% in dark;
/// sidebar/041 and 047: about white 13% in light, with 12 pt clear before the next row): a band under the header that
/// draws one 1 pt `listRule` line 7 pt from its top, inset `listRowInset` from both sides, and leaves 12 pt under it
/// before the list starts. The list scrolls below it, so the line stays under the header.
package final class ListHeaderRule: NSView {
    /// The band's height: 7 pt above the line, the line, 12 pt under it.
    package static let band: CGFloat = lineTop + 1 + 12
    /// The line's distance from the band's top.
    package static let lineTop: CGFloat = 7

    /// A band with its line.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks reach the list below.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The line's frame in the band (tests read it back).
    package var lineFrame: NSRect {
        let inset = FabricMetric[.listRowInset]
        return NSRect(x: inset, y: Self.lineTop, width: max(bounds.width - 2 * inset, 0), height: 1)
    }

    /// The line's colour in the current appearance (tests read it back).
    package var lineColour: NSColor {
        FabricColor.resolved(.listRule, in: DesignAppearance(effectiveAppearance, contrast: .standard)).color
    }

    /// The line.
    package override func draw(_ dirtyRect: NSRect) {
        lineColour.setFill()
        lineFrame.fill(using: .sourceOver)
    }

    /// Redraws in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// What the list header shows.
package struct ListHeaderContent: Equatable {
    /// The scope's or view's name (the account's server, a space's name, "Direct messages").
    package let title: String
    /// The first line of a space's topic.
    package let topic: String?
    /// The filter that is on, by name ("Unread", a tag's name); nil when none is.
    package let filter: String?
    /// Which view the header heads.
    package let kind: ListHeaderKind
    /// Whether the Unread filter is on (the DMs view's switch).
    package let unread: Bool

    /// Content from its parts.
    package init(title: String, topic: String?, filter: String?, kind: ListHeaderKind = .home, unread: Bool = false) {
        self.title = title
        self.topic = topic
        self.filter = filter
        self.kind = kind
        self.unread = unread
    }
}

/// The view a list header heads (DESIGN.md 3.4.2, 3.5.5).
package enum ListHeaderKind: Equatable {
    /// The Home view of the whole account: the account's server with a chevron that opens the account menu, as Slack's
    /// workspace name; Filter and New Message.
    case home
    /// The Home view of a space: the name and a chevron open the space menu; Filter and New Message.
    case space
    /// The DMs view: the Unread switch and New Message.
    case directMessages
}

/// An image view that takes no clicks, so they reach the view below it (the space menu's chevron over its button).
final class ClickThroughImageView: NSImageView {
    /// Never the view hit.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The list header's scope name and chevron (C32): one button with 4 pt of padding, a `listHover` fill on hover
/// (radius 6), that opens the scope's menu below itself: the account menu in the whole account (Slack's workspace menu),
/// the space menu in a space.
package final class ListScopeButton: NSView {
    /// The scope's menu, built when the button is clicked; nil leaves the click without a menu.
    package var scopeMenu: () -> NSMenu? = { nil }
    /// Whether the pointer is over the button.
    private var hovered = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A button with no menu.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The hover fill lives on the layer.
    package override var wantsUpdateLayer: Bool {
        true
    }

    /// Draws the hover fill.
    package override func updateLayer() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        layer?.cornerRadius = RoomListRowView.pillRadius(.compact)
        layer?.backgroundColor = hovered ? FabricColor.resolved(.listHover, in: appearance).color.cgColor : nil
    }

    /// Opens the scope's menu under the button.
    package override func mouseDown(with event: NSEvent) {
        _ = accessibilityPerformPress()
    }

    /// Takes keyboard focus from Tab and the key-view loop (3.4.10, C32), as the header's other buttons do.
    package override var acceptsFirstResponder: Bool {
        true
    }

    /// Space and Return open the scope's menu while the button has keyboard focus.
    package override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case " ", "\r", "\u{3}": _ = accessibilityPerformPress()
        default: super.keyDown(with: event)
        }
    }

    /// The focus ring follows the button's rounded fill.
    package override var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The focus ring's shape: the hover fill's rounded rectangle.
    package override func drawFocusRingMask() {
        let radius = RoomListRowView.pillRadius(.compact)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// Opens the scope's menu under the button (a click, or VoiceOver's press); a menu with no item to show is not
    /// opened.
    package override func accessibilityPerformPress() -> Bool {
        guard let menu = scopeMenu() else {
            return false
        }
        menu.update()
        guard menu.items.contains(where: { !$0.isHidden && !$0.isSeparatorItem }) else {
            return false
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        return true
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered.
    package override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    /// The pointer left.
    package override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    /// The header lays it out with its name.
    package override var isFlipped: Bool {
        true
    }
}

/// The DMs view's Unread switch, Slack's own (sidebar/011, 031, 032): a 27 x 17 pt capsule. Off, its 1 pt outline and
/// its 11 pt knob at the leading end are `listText` on the pane; on, the capsule fills with `listSelected`, the selected
/// row's pill, and the knob in `listSelectedText` sits at the trailing end, as Slack's switch takes its theme's
/// selection colour. Never the system's glass switch. A click or VoiceOver's press flips it and sends its action.
package final class ListSwitch: NSControl {
    /// The switch's size.
    package static let size = NSSize(width: 27, height: 17)
    /// The knob's diameter.
    package static let knob: CGFloat = 11
    /// The outline's width.
    private static let outline: CGFloat = 1

    /// Whether the switch is on.
    package var state = NSControl.StateValue.off {
        didSet {
            needsDisplay = true
            setAccessibilityValue(state == .on ? 1 : 0)
        }
    }
    /// Whether Keyboard Navigation (System Settings > Keyboard) is on, read each time AppKit asks whether the switch
    /// takes keyboard focus: its window's setting (`ShellWindow.keyboardNavigation`) unless a test sets its own.
    package var keyboardNavigation: (() -> Bool)?

    /// An off switch.
    package init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityValue(0)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The switch's size.
    package override var intrinsicContentSize: NSSize {
        Self.size
    }

    /// The knob's frame in the switch's bounds (tests read it back).
    package var knobFrame: NSRect {
        let inset = (bounds.height - Self.knob) / 2
        let x = state == .on ? bounds.maxX - inset - Self.knob : bounds.minX + inset
        return NSRect(x: x, y: bounds.minY + inset, width: Self.knob, height: Self.knob)
    }

    /// The capsule and the knob.
    package override func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let radius = bounds.height / 2
        if state == .on {
            FabricColor.resolved(.listSelected, in: appearance).color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            FabricColor.resolved(.listSelectedText, in: appearance).color.setFill()
        } else {
            let line = FabricColor.resolved(.listText, in: appearance).color
            line.setStroke()
            let track = bounds.insetBy(dx: Self.outline / 2, dy: Self.outline / 2)
            let path = NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2)
            path.lineWidth = Self.outline
            path.stroke()
            line.setFill()
        }
        NSBezierPath(ovalIn: knobFrame).fill()
    }

    /// Flips the switch on a click.
    package override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            return
        }
        flip()
    }

    /// Takes keyboard focus while enabled and Keyboard Navigation is on, as the system switch it stands in for and the
    /// header's other controls do (3.4.10): Tab and the key-view loop then stop on it. With Keyboard Navigation off it
    /// refuses, so a click flips it and leaves keyboard focus where it was (the room list keeps its arrow keys): the
    /// window makes a clicked view first responder whenever the view accepts.
    package override var acceptsFirstResponder: Bool {
        isEnabled && (keyboardNavigation?() ?? ShellWindow.keyboardNavigation(for: self))
    }

    /// Space flips the switch while it has keyboard focus.
    package override func keyDown(with event: NSEvent) {
        guard isEnabled, event.charactersIgnoringModifiers == " " else {
            super.keyDown(with: event)
            return
        }
        flip()
    }

    /// The focus ring follows the capsule.
    package override var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The focus ring's shape: the capsule.
    package override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    /// Flips the switch as a click does.
    package override func performClick(_ sender: Any?) {
        flip()
    }

    /// VoiceOver's press flips the switch.
    package override func accessibilityPerformPress() -> Bool {
        flip()
        return true
    }

    /// Turns the switch over and sends its action.
    private func flip() {
        state = state == .on ? .off : .on
        sendAction(action, to: target)
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A list header button (C32): a 26 x 24 pt plain symbol in `listText` (`listTextUnread` while emphasised) with a
/// `listHover` fill on hover.
package final class ListHeaderButton: KeyStopButton {
    /// The symbol.
    package var symbol = SymbolName.line3HorizontalDecrease {
        didSet { restyle() }
    }
    /// Whether the button shows a state that is on (a filter).
    package var emphasised = false {
        didSet { restyle() }
    }
    /// Whether the pointer is over the button.
    private var hovered = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A plain button.
    package init() {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        title = ""
        setButtonType(.momentaryChange)
        wantsLayer = true
        restyle()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The symbol's point size: Slack's compose glyph is 18 pt across (owner-02, sidebar/046), which `square.and.pencil`
    /// draws at 18.5 pt; Filter keeps 15 pt, Slack's 14 x 10 pt filter glyph.
    package var symbolSize: CGFloat {
        symbol == .squareAndPencil ? 18.5 : 15
    }

    /// The symbol's drawn ink, in points (tests read it back).
    package var symbolInk: CGRect? {
        image.map { GlyphInk.bounds(of: $0, key: SymbolUse(symbol, symbolSize, .regular)) }
    }

    /// Applies the symbol and its colour.
    private func restyle() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        image = FabricSymbol.image(SymbolUse(symbol, symbolSize, .regular))
        contentTintColor = FabricColor.resolved(emphasised ? .listTextUnread : .listText, in: appearance).color
        layer?.cornerRadius = RoomListRowView.pillRadius(.compact)
        layer?.backgroundColor = hovered ? FabricColor.resolved(.listHover, in: appearance).color.cgColor : nil
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered.
    package override func mouseEntered(with event: NSEvent) {
        hovered = true
        restyle()
    }

    /// The pointer left.
    package override func mouseExited(with event: NSEvent) {
        hovered = false
        restyle()
    }
}

/// The list pane's status line at its foot ("Catching up…", the offline line, "Loading rooms"): one line of 12 pt
/// `listMeta` 16 pt from both edges, so it reads on the pane's wash in light and dark (2.9.5: everything on the pane
/// draws the list roles), re-resolved when the appearance changes.
package final class ListStatusLine: NSView {
    /// The text.
    private let label = RowLabel()

    /// An empty line.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(label)
        setAccessibilityElement(false)
        setAccessibilityRole(.staticText)
        restyle()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The text shown, if any.
    package var text: String? {
        label.stringValue.isEmpty ? nil : label.stringValue
    }

    /// The colour the text draws in (tests read it back).
    package var textColor: NSColor? {
        label.textColor
    }

    /// Shows `text`, or nothing.
    package func show(_ text: String?) {
        label.stringValue = text ?? ""
        restyle()
        setAccessibilityElement(text != nil)
        setAccessibilityLabel(text)
        needsLayout = true
    }

    /// The label 16 pt from both edges, centred.
    package override func layout() {
        super.layout()
        label.sizeToFit()
        let height = label.frame.height
        label.frame = NSRect(x: 16, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - 32, 0), height: height)
    }

    /// Re-resolves the colour in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The font and `listMeta` in the current appearance.
    private func restyle() {
        label.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        label.textColor = FabricColor.resolved(.listMeta, in: DesignAppearance(effectiveAppearance, contrast: .standard)).color
    }
}

/// The list pane's root view: it tells the list when it is about to move into a window, so the list follows that
/// window's key state.
final class ListPaneView: NSView {
    /// Told with the new window, if any.
    var onWindow: (NSWindow?) -> Void = { _ in }

    /// Reports the window the view moves into.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        onWindow(newWindow)
    }
}
