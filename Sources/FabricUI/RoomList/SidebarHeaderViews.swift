package import AppKit
package import FabricComponents
internal import FabricStrings

/// A section header row of the list pane ([C33 Section header], DESIGN.md 3.4.3), Slack's: 28 pt, with 10 pt of space
/// above every section but the first. One treatment in light and dark, as Slack's sidebar draws its sections in both
/// (sidebar/042, sidebar/046, owner-02): Slack's filled caret (pointing down, right when collapsed) centred on the rows'
/// glyph column at x 30, then the name in 15 pt Regular `listText` at x 48, on the rows' names; a collapsed section that
/// holds an unread row reads Bold in `listTextUnread`. Only the colours differ between the modes. A click anywhere on it
/// collapses or expands the section; its menu (3.4.5) is the room list's. In a right-to-left language both are measured
/// from the right edge and a collapsed section's caret points left, toward the name.
package final class SidebarSectionHeaderView: NSTableRowView, HoverLook {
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
    package private(set) var hovered = false
    /// Whether the header holds the list's keyboard cursor (C33: the focus ring on the pill).
    package var keyboardFocused = false {
        didSet {
            if keyboardFocused != oldValue {
                restyle()
            }
        }
    }
    /// Shows or drops the hover look; the room list's one tracker decides which row has it (`HoverTracker`).
    package func showHover(_ hovered: Bool) {
        guard hovered != self.hovered else {
            return
        }
        self.hovered = hovered
        restyle()
    }
    /// The caret and the name, mirrored in a right-to-left language.
    private var mirrored = MirroredParts()
    /// The element VoiceOver reads and presses for the header: a disclosure triangle named for the section and its
    /// count, expanded or not, whose press collapses or expands it.
    package let pressTarget = RowPressTarget()
    /// What VoiceOver reads for the header ("Channels, 4 conversations, expanded").
    package private(set) var spokenLabel: String?

    /// The reuse identifier of section headers.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.section")

    /// An empty header.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(chevron)
        addSubview(label)
        identifier = Self.reuseIdentifier
        // VoiceOver reads and presses the header through its target (`RowPressTarget`): a press on the cell AppKit
        // makes of the row view answers failure out of process although it acts.
        pressTarget.install(in: self)
        pressTarget.role = .disclosureTriangle
        pressTarget.read = { [weak self] in self?.spokenLabel }
        pressTarget.expanded = { [weak self] in self?.header.map { !$0.collapsed } }
        pressTarget.value = { [weak self] in self?.header.map { $0.collapsed ? 0 : 1 } }
        pressTarget.focused = { [weak self] in self?.keyboardFocused ?? false }
        pressTarget.press = { [weak self] in self?.toggle() ?? false }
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

    /// The part of a header row `row` (in the flipped table's coordinates) that is the drawn heading: the whole row for
    /// the first section, below the 10 pt gap for every other. Only this face hovers, shows the pointing hand and
    /// collapses on a click; the gap above it is inert (B-110).
    nonisolated package static func face(of row: NSRect, first: Bool) -> NSRect {
        let gap = first ? 0 : FabricMetric[.listSectionGap]
        return NSRect(x: row.minX, y: row.minY + gap, width: row.width, height: max(row.height - gap, 0))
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

    /// The caret itself (tests follow its turn).
    package var caret: SectionCaretView {
        chevron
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

    /// Shows `header`; a person's fold of the same section turns its caret over `caretTurn` seconds (B-24), every other
    /// change at once.
    package func configure(_ header: SidebarHeader, listSize: ListSize = .medium, caretTurn: TimeInterval = 0) {
        let turns = caretTurn > 0 && self.header?.section == header.section && self.header?.collapsed != header.collapsed
        let caretBefore = chevron.turn
        self.header = header
        self.listSize = listSize
        label.stringValue = header.section.title
        restyle()
        if turns {
            chevron.point(ahead: header.collapsed, turningFor: caretTurn, from: caretBefore)
        }
    }

    /// Applies the symbols, font and colours.
    private func restyle() {
        guard let header else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let bold = header.collapsed && header.unread
        let colour = FabricColor.resolved(bold ? .listTextUnread : .listText, in: appearance).color
        chevron.pointsAhead = header.collapsed
        chevron.colour = colour
        label.font = FabricFont.font(bold ? .listSection : .listRow, list: listSize)
        label.textColor = colour
        spokenLabel =
            header.collapsed
            ? L10n.a11yListSectionCollapsed(section: header.section.title, count: header.count)
            : L10n.a11yListSectionExpanded(section: header.section.title, count: header.count)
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
        let caretCentre = FabricMetric[.listChevronCentre]
        chevron.frame = NSRect(x: caretCentre - side / 2, y: (centreY - side / 2).rounded(), width: side, height: side)
        let x = FabricMetric[.listSectionLabel] - SidebarRowMetrics.labelPadding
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
        let plate = SidebarRowPlate(.section(gap: gap), in: bounds, metrics: SidebarRowMetrics.plate)
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        if hovered {
            plate.drawFill(FabricColor.resolved(.listHover, in: appearance).color)
        }
        if keyboardFocused {
            plate.drawFocus(FabricColor.resolved(.focusRing, in: appearance).color)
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

    /// VoiceOver's press collapses or expands the section, as a click does.
    package func toggle() -> Bool {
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
}

/// The list header ([C32 List header], DESIGN.md 3.4.2, 3.5.5): the scope's name in 18 pt Black `listTextUnread` 20 pt
/// from the pane's leading edge, as Slack's workspace name: in the whole account the account's server (Slack's
/// workspace) and in a space the space's name, each with Slack's thin chevron 9 pt after it, the name and chevron one
/// button that opens the account menu or the space menu. A space's topic and the Unread switch follow the title. In DMs
/// the Unread switch sits on the title line. It uses the rail's short title when the full
/// name won't fit. Filter and New Message are trailing, 26 x 24 pt plain symbols in `listText`, 4 pt
/// apart, 12 pt from the trailing edge, centred on the name row, with `listHover` fills on hover.
/// While a filter is on, Filter shows `line.3.horizontal.decrease.circle.fill` in `listTextUnread` and its tooltip and
/// label name the filter, so the state is a shape as well as a fill.
package final class ListHeaderView: NSView {
    /// Text, compose and the Unread switch follow the pane's scoped colors.
    package var sidebarPalette = SidebarPalette.workspace {
        didSet {
            guard sidebarPalette != oldValue else { return }
            newMessage.sidebarPalette = sidebarPalette
            unreadSwitch.sidebarPalette = sidebarPalette
            restyle()
        }
    }
    /// In the whole account and in a space, the button the name and its chevron make, which opens the account menu or the
    /// space menu (C32).
    package let scopeButton = ListScopeButton()
    /// The scope menu's chevron after the name; clicks pass through it to the button below.
    private let chevron = ClickThroughImageView()
    /// The scope's name.
    private let name = RowLabel()
    /// The full title and its optional compact visual form use the same typography.
    private var styledTitles: (full: NSAttributedString, compact: NSAttributedString?)?
    /// A space's topic.
    private let topic = RowLabel()
    /// The Filter button.
    package let filter = ListHeaderButton()
    /// The New Message button.
    package let newMessage = ListHeaderButton()
    /// The switch bound to the window's Unread filter.
    package let unreadSwitch = ListSwitch()
    /// The switch's label.
    private let switchLabel = RowLabel()
    /// What the header shows.
    package private(set) var content = ListHeaderContent(title: "", topic: nil, filter: nil)
    /// The parts mirrored in a right-to-left language.
    private var mirrored = MirroredParts()

    /// A click on the Unread caption flips the switch beside it, sending its action as a click on the switch does.
    @objc private func captionClicked(_ sender: NSClickGestureRecognizer) {
        pressCaption()
    }

    /// The Unread caption's press: flips the enabled switch (tests press it here).
    package func pressCaption() {
        guard !unreadSwitch.isHidden, unreadSwitch.isEnabled else {
            return
        }
        unreadSwitch.performClick(nil)
    }

    /// Whether the Unread switch shows (tests read it back).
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
        // The caption is part of the switch, as a titled macOS switch's title is: a click on it, acting on release,
        // flips the switch (B-117).
        switchLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(captionClicked(_:))))
        name.setVoiceOverElement(true)
        name.setVoiceOverRole(.staticText)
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

    /// The original header height before adding the dedicated Unread row.
    private var titleAndTopicHeight: CGFloat {
        let heights = MetricToken.listHeader.numbers
        return content.topic == nil ? heights[1] : heights[0]
    }

    /// The height of the labeled Unread row.
    private var unreadRowHeight: CGFloat { MetricToken.listHeaderButton.numbers[1] }

    /// DMs has room for the Unread switch on the title line. Workspace and space titles get their full width.
    package var height: CGFloat {
        titleAndTopicHeight + (content.kind == .directMessages ? 0 : unreadRowHeight)
    }

    /// Whether the title was cut short to leave room for the controls (tests read it back).
    package private(set) var titleTruncated = false

    /// Whether the Unread switch shows its label (tests read it back).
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

    /// The scope name as spoken, even when the drawn title is abbreviated.
    package var spokenTitle: String? {
        name.cell?.accessibilityValue() as? String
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
        scopeButton.isHidden = content.kind == .directMessages
        chevron.isHidden = scopeButton.isHidden
        name.setVoiceOverElement(scopeButton.isHidden)
        name.setVoiceOverValue(scopeButton.isHidden ? content.title : nil)
        scopeButton.setAccessibilityLabel(content.kind == .space ? L10n.a11ySpaceMenu(space: content.title) : content.title)
        topic.stringValue = content.topic ?? ""
        topic.isHidden = content.topic == nil
        filter.isHidden = content.kind == .directMessages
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
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        let titleInk = sidebarPalette.color(.listTextUnread, in: appearance)
        let titleStyle = FabricFont.attributes(.listScopeName).merging([.foregroundColor: titleInk]) { _, ink in ink }
        let style = SidebarHeaderLayout.Style(
            title: titleStyle, topic: (FabricFont.font(.listScopeTopic), sidebarPalette.color(.listMeta, in: appearance)),
            unread: (FabricFont.font(.listSwitchLabel), sidebarPalette.color(.listText, in: appearance)),
            chevron: (FabricSymbol.image(SymbolUse(.chevronDown, 10, .medium)), titleInk))
        let full = style.formattedTitle(content.title)
        let compact = content.kind == .directMessages ? style.formattedTitle(L10n.railDirectMessages()) : nil
        styledTitles = (full, compact)
        style.apply(title: full, name: name, topic: topic, unread: switchLabel, chevron: chevron)
        needsLayout = true
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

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
        guard let styledTitles else { return }
        mirrored.begin(parts)
        defer { mirrored.end(parts, LayoutMirror(self)) }
        let button = MetricToken.listHeaderButton.numbers
        let metrics = SidebarHeaderLayout.Metrics(
            leading: FabricMetric[.listHeaderLeading], trailing: FabricMetric[.listHeaderTrailing], baseline: FabricMetric[.listTitleBaseline],
            button: CGSize(width: button[0], height: button[1]))
        let ascent = FabricFont.font(.listScopeName).ascender
        let fullTitle = SidebarHeaderLayout.measureName(styledTitles.full, in: name, ascent: ascent)
        let compactTitle = styledTitles.compact.map { SidebarHeaderLayout.measureName($0, in: name, ascent: ascent) }
        topic.sizeToFit()
        switchLabel.sizeToFit()
        let shown = [newMessage, filter].filter { !$0.isHidden }
        let frames = SidebarHeaderLayout.frames(
            width: bounds.width, metrics: metrics,
            name: fullTitle, compactName: compactTitle,
            topic: .init(size: topic.frame.size, ascent: FabricFont.font(.listScopeTopic).ascender), buttons: shown.count,
            chevron: chevron.isHidden ? nil : chevron.image?.size,
            unread: (switchLabel.frame.size, ListSwitch.size),
            unreadRowCentre: content.kind == .directMessages ? nil : titleAndTopicHeight + unreadRowHeight / 2)
        for (view, frame) in zip(shown, frames.buttons) { view.frame = frame }
        if compactTitle != nil && !frames.usesCompactName {
            name.attributedStringValue = styledTitles.full
        }
        name.frame = frames.name
        topic.frame = frames.topic
        titleTruncated = frames.truncated
        if let arrow = frames.chevron { chevron.frame = arrow }
        if let menu = frames.menu { scopeButton.frame = menu }
        if let toggle = frames.unread {
            switchLabel.frame = toggle.caption
            unreadSwitch.frame = toggle.control
        }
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

/// The list header's scope name and chevron (C32): one button with 4 pt of padding, a `listHover` fill on hover
/// (radius 6), that opens the scope's menu below itself: the account menu in the whole account (Slack's workspace menu),
/// the space menu in a space.
package final class ListScopeButton: NSView, PointerHoverable {
    /// The scope's menu, built when the button is clicked; nil leaves the click without a menu.
    package var scopeMenu: () -> NSMenu? = { nil }
    /// Whether the pointer is over the button.
    private var hovered = false
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
        if hovered {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }

    /// The pointer's shape over the button: the pointing hand while it is hovered, as over anything a click acts on.
    package let pointerCursor = PointerCursor()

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
        SidebarHeaderLayout.applyHover(
            to: self, hovered: hovered, fill: FabricColor.resolved(.listHover, in: appearance).color, radius: RoomListRowView.pillRadius(.compact))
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
        SidebarHeaderLayout.fillFocusMask(in: bounds, radius: RoomListRowView.pillRadius(.compact))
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
        // Slack's opaque menu card under the name, leading edges aligned (A67: the system's glass menu showed the list's
        // names through its rows).
        return MenuCard.show(menu, from: self, placement: .belowLeading) != nil
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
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
    /// The switch and its knob take their colors from the sidebar's destination.
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { needsDisplay = true } }
    }
    /// The switch's size.
    package static let size = SidebarHeaderLayout.switchSize
    /// The knob's diameter.
    package static let knob = SidebarHeaderLayout.switchKnob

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
        SidebarHeaderLayout.switchKnobFrame(in: bounds, isOn: state == .on)
    }

    /// The capsule and the knob.
    package override func draw(_ dirtyRect: NSRect) {
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        SidebarHeaderLayout.drawSwitch(
            in: bounds, knob: knobFrame, isOn: state == .on, off: sidebarPalette.color(.listText, in: appearance),
            track: sidebarPalette.color(.listSelected, in: appearance),
            onKnob: sidebarPalette.color(.listSelectedText, in: appearance), pressed: press.isPressed)
    }

    /// The pointer's press: the knob stretches on pointer-down, the switch flips on release inside, and a drag out
    /// cancels it (DECISIONS rule 6, B-129).
    private lazy var press = makePress()

    /// A press that redraws the knob as it is held and released, and flips the switch when it completes.
    private func makePress() -> PressGesture {
        PressGesture(face: { [weak self] _ in self?.needsDisplay = true }, action: { [weak self] in self?.flip() })
    }

    /// Whether the switch shows its held look (tests read it back).
    package var isPressed: Bool {
        press.isPressed
    }

    /// A press begins; nothing flips until the release.
    package override func mouseDown(with event: NSEvent) {
        press.mouseDown(event, in: self, enabled: isEnabled)
    }

    /// A drag out cancels the press.
    package override func mouseDragged(with event: NSEvent) {
        press.mouseDragged(event, in: self)
    }

    /// A release inside flips the switch.
    package override func mouseUp(with event: NSEvent) {
        press.mouseUp(event, in: self)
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
        SidebarHeaderLayout.fillFocusMask(in: bounds, radius: bounds.height / 2)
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
package final class ListHeaderButton: KeyStopButton, PointerHoverable {
    /// Ink and hover fill take their colors from the sidebar's destination.
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { restyle() } }
    }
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
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        restyle()
        if hovered {
            pointerCursor.follow(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }

    /// The pointer's shape over the button: the pointing hand while it is hovered, as over anything a click acts on.
    package let pointerCursor = PointerCursor()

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
        SidebarHeaderLayout.glyphSize(compose: symbol == .squareAndPencil)
    }

    /// The symbol's drawn ink, in points (tests read it back).
    package var symbolInk: CGRect? {
        image.map { GlyphInk.bounds(of: $0, key: SymbolUse(symbol, symbolSize, .regular)) }
    }

    /// Applies the symbol and its colour.
    private func restyle() {
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        image = FabricSymbol.image(SymbolUse(symbol, symbolSize, .regular))
        contentTintColor = sidebarPalette.color(emphasised ? .listTextUnread : .listText, in: appearance)
        SidebarHeaderLayout.applyHover(
            to: self, hovered: hovered, fill: sidebarPalette.color(.listHover, in: appearance), radius: RoomListRowView.pillRadius(.compact))
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }

}

/// The sidebar's header rule with the app's inset and ink.
extension ListHeaderRule {
    /// Uses the shared divider with the sidebar's measured inset and current ink.
    package convenience init() {
        self.init(inset: FabricMetric[.listRowInset]) { native in
            FabricColor.resolved(.listRule, in: DesignAppearance(native, contrast: .standard)).color
        }
    }
}
