package import AppKit
package import FabricComponents
internal import FabricStrings

/// A section header row of the list pane ([C33 Section header], DESIGN.md 3.4.3), Slack's: 28 pt, with 10 pt of space
/// above every section but the first, one treatment in light and dark but for the colours. The rooms, direct messages
/// and favourites sections show Slack's Channels, Direct messages and Starred icons at rest, centred at x 24 inside the
/// pane's rim; under the pointer or the keyboard cursor the icon fades into Slack's filled caret over 80 ms, and back
/// when it leaves, as Slack's headings do (the caret pointing down, or right when collapsed). Every other section shows
/// the caret at rest. The name follows in 15 pt Regular `listText` at x 40, each 16 pt before the rows' glyphs and
/// names; a collapsed section that holds an unread row reads Bold in `listTextUnread`, and the icon and the caret take
/// the name's colour.
///
/// Under the pointer the heading takes Slack's `listHover` plate with 4 pt corners and, at once, its buttons: 20 pt
/// boxes 4 pt apart, the last 8 pt inside the plate's trailing edge, + on the rooms and direct messages sections (New
/// Group or Room, New Message) and More actions where the section has a menu (3.4.5), which opens beside it and keeps
/// the buttons shown until it closes; the name narrows to end where they begin. A click anywhere else collapses or
/// expands the section. In a right-to-left language every part is measured from the right edge and a collapsed
/// section's caret points left, toward the name.
package final class SidebarSectionHeaderView: NSTableRowView, HoverLook {
    var sidebarPalette = SidebarPalette.workspace {
        didSet {
            guard sidebarPalette != oldValue else { return }
            for button in [addButton, browseButton, moreButton] { button.colours = Self.buttonColours(sidebarPalette) }
            restyle()
            needsDisplay = true
        }
    }
    /// The disclosure caret.
    private let chevron = SectionCaretView()
    /// The section's icon at rest, drawn only for a section that has one.
    private let icon = SectionIconView()
    /// The name.
    private let label = RowLabel()
    /// The + of the rooms and direct messages sections.
    private let addButton: IconButton
    /// More actions, which opens the section's menu.
    private let moreButton: IconButton
    /// Browse, between the + and More actions on the rooms heading, which opens the public room directory.
    private let browseButton: IconButton
    /// The header shown.
    package private(set) var header: SidebarHeader?
    /// Collapses or expands the section: VoiceOver's press on the header (3.4.10), as a click on it does.
    package var onToggle: (SidebarSectionID) -> Void = { _ in }
    /// The section's menu (3.4.5), the one a secondary click on the heading opens; More actions shows only where there
    /// is one, asked again each time the buttons appear (Mark All as Read comes and goes with the unread rows).
    package var sectionMenu: (SidebarHeader) -> NSMenu? = { _ in nil }
    /// The list size.
    private var listSize = ListSize.medium
    /// Whether the pointer is over the header.
    package private(set) var hovered = false
    /// Whether the header holds the list's keyboard cursor (C33: the focus ring on the pill).
    package var keyboardFocused = false {
        didSet {
            if keyboardFocused != oldValue {
                applyLook(animated: true)
            }
        }
    }
    /// Whether the section's menu shows from More actions, which keeps the buttons shown until it closes.
    package private(set) var menuShown = false
    /// Whether More actions joins the buttons this time they show.
    private var hasMenu = false
    /// Shows or drops the hover look; the room list's one tracker decides which row has it (`HoverTracker`).
    package func showHover(_ hovered: Bool) {
        guard hovered != self.hovered else {
            return
        }
        self.hovered = hovered
        applyLook(animated: true)
    }
    /// The parts mirrored in a right-to-left language.
    private var mirrored = MirroredParts()
    /// The element VoiceOver reads and presses for the header: a disclosure triangle named for the section and its
    /// count, expanded or not, whose press collapses or expands it.
    package let pressTarget = RowPressTarget()
    /// What VoiceOver reads for the header ("Channels, 4 conversations, expanded").
    package private(set) var spokenLabel: String?

    /// The reuse identifier of section headers.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.section")
    /// The icon's and the caret's cross-fade, Slack's `opacity 80ms ease`.
    nonisolated package static let crossFade: CFTimeInterval = 0.08
    /// The key of the icon's and the caret's fades.
    private static let fadeKey = "fabric.section-heading.fade"
    /// The identifier of the heading's buttons, by which the list lets them take their own presses.
    package static let buttonIdentifier = NSUserInterfaceItemIdentifier("roomList.section.button")

    /// An empty header.
    package override init(frame frameRect: NSRect) {
        addButton = Self.button(SlackGlyph.plus, label: L10n.sidebarSectionNewRoom())
        moreButton = Self.button(SlackGlyph.verticalEllipsis, label: L10n.sidebarSectionMoreActions())
        browseButton = Self.button(image: SlackComposerGlyph.quickSwitch.image(side: SlackGlyph.plusSize.width), label: L10n.sidebarAddRoomsBrowse())
        super.init(frame: frameRect)
        wantsLayer = true
        for part in [icon, chevron, label, addButton, browseButton, moreButton] as [NSView] {
            addSubview(part)
        }
        addButton.target = self
        addButton.action = #selector(addClicked(_:))
        moreButton.target = self
        moreButton.action = #selector(moreClicked(_:))
        browseButton.target = self
        browseButton.action = #selector(browseClicked(_:))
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

    /// A section button: Slack's glyph at its 15 pt scale in `listText`, `listTextUnread` (Slack's #F8F8F8 in dark) on
    /// a `listHover` plate under the pointer, which come and go at once; hidden until the heading is hovered.
    private static func button(_ glyph: SlackGlyph, label: String) -> IconButton {
        // Slack's own outlines span their whole canvas at the button's glyph size; the drawn ones are scaled to it.
        button(image: glyph.outline == nil ? glyph.image(scale: SlackGlyph.sectionButtonScale, label: "") : glyph.image(label: ""), label: label)
    }

    /// A section button showing `image`.
    private static func button(image: NSImage, label: String) -> IconButton {
        let button = IconButton(image: image, label: label, shape: .sectionHeading)
        button.colours = buttonColours(.workspace)
        button.fadesHover = false
        button.identifier = buttonIdentifier
        button.isHidden = true
        return button
    }

    private static func buttonColours(_ palette: SidebarPalette) -> IconButtonColours {
        let colour = { (role: ThemeColourRole) in
            NSColor(name: nil) { palette.color(role, in: palette.appearance($0)) }
        }
        return IconButtonColours(ink: colour(.listText), hoverInk: colour(.listTextUnread), hover: colour(.listHover), pressed: colour(.listHover))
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

    /// The icon's frame as laid out (tests read it back).
    package var iconFrame: NSRect {
        icon.frame
    }

    /// The name's frame as laid out (tests read it back).
    package var titleFrame: NSRect {
        label.frame
    }

    /// The heading's plate in its bounds: below the gap, inset as the rows' pills, with Slack's 4 pt corners; nil before
    /// a header is shown.
    package var plate: SidebarRowPlate? {
        header.map { SidebarRowPlate(.section(gap: $0.first ? 0 : FabricMetric[.listSectionGap]), in: bounds, metrics: SidebarRowMetrics.plate) }
    }

    /// Whether the caret points toward the name, for a collapsed section (tests read it back).
    package var caretPointsAhead: Bool {
        chevron.pointsAhead
    }

    /// The caret itself (tests follow its turn).
    package var caret: SectionCaretView {
        chevron
    }

    /// Whether the caret shows, at the end of any fade under way (tests read it back).
    package var caretShown: Bool {
        !chevron.isHidden && chevron.alphaValue > 0
    }

    /// The icon the heading shows at rest, if any (tests read it back).
    package var iconGlyph: SlackGlyph? {
        icon.glyph
    }

    /// Whether the icon shows, at the end of any fade under way (tests read it back).
    package var iconShown: Bool {
        icon.glyph != nil && icon.alphaValue > 0
    }

    /// The buttons shown, leading first (tests read them back).
    package var shownButtons: [IconButton] {
        [addButton, browseButton, moreButton].filter { !$0.isHidden }
    }

    /// The name's font as drawn (tests read it back).
    package var titleFont: NSFont? {
        label.font
    }

    /// The name's colour as drawn (tests read it back).
    package var titleColor: NSColor? {
        label.textColor
    }

    /// Whether `view` is one of the heading's buttons, or inside one, which take their own clicks.
    package func takesOwnClick(_ view: NSView) -> Bool {
        [addButton, browseButton, moreButton].contains { view === $0 || view.isDescendant(of: $0) }
    }

    /// Shows `header`; a person's fold of the same section turns its caret over `caretTurn` seconds (B-24), every other
    /// change at once.
    package func configure(_ header: SidebarHeader, listSize: ListSize = .medium, caretTurn: TimeInterval = 0) {
        let turns = caretTurn > 0 && self.header?.section == header.section && self.header?.collapsed != header.collapsed
        let caretBefore = chevron.turn
        let sectionChanged = self.header?.section != header.section
        self.header = header
        self.listSize = listSize
        label.stringValue = header.section == .invitations && header.unread
            ? "\(header.section.title) (\(header.count.formatted()))" : header.section.title
        icon.glyph = header.section.headingIcon
        if let add = header.section.headingAdd {
            let name = add == .newMessage ? L10n.menuNewMessage() : L10n.sidebarSectionNewRoom()
            addButton.toolTip = name
            addButton.setVoiceOverLabel(name)
        }
        restyle()
        applyLook(animated: !sectionChanged)
        if turns {
            chevron.point(ahead: header.collapsed, turningFor: caretTurn, from: caretBefore)
        }
    }

    /// Applies the symbols, font and colours.
    private func restyle() {
        guard let header else {
            return
        }
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        let bold = header.unread && (header.collapsed || header.section == .invitations)
        let colour = sidebarPalette.color(bold ? .listTextUnread : .listText, in: appearance)
        chevron.pointsAhead = header.collapsed
        chevron.colour = colour
        icon.colour = colour
        label.font = FabricFont.font(bold ? .listSection : .listRow, list: listSize)
        label.textColor = colour
        spokenLabel =
            header.collapsed
            ? L10n.a11yListSectionCollapsed(section: header.section.title, count: header.count)
            : L10n.a11yListSectionExpanded(section: header.section.title, count: header.count)
        needsLayout = true
        needsDisplay = true
    }

    /// Applies the pointer's and the keyboard's looks: the buttons at once while hovered or while the menu shows, and
    /// the caret in the icon's place while hovered or holding the keyboard cursor, faded over 80 ms when `animated`.
    /// The plate follows in `drawBackground(in:)`.
    private func applyLook(animated: Bool) {
        guard let header else {
            return
        }
        let showsButtons = hovered || menuShown
        if showsButtons && shownButtons.isEmpty {
            hasMenu = sectionMenu(header) != nil
        }
        addButton.isHidden = !(showsButtons && header.section.headingAdd != nil)
        browseButton.isHidden = !(showsButtons && header.section == .rooms)
        moreButton.isHidden = !(showsButtons && hasMenu)
        let caretShows = icon.glyph == nil || hovered || keyboardFocused
        fade(chevron, to: caretShows ? 1 : 0, animated: animated)
        fade(icon, to: caretShows ? 0 : 1, animated: animated)
        needsLayout = true
        needsDisplay = true
    }

    /// Fades `part` to `alpha` from where it shows now, Slack's 80 ms `ease`, holding its first frame until the fade
    /// begins (`ReachableHover.holdFirstFrame`); at once without `animated`.
    private func fade(_ part: NSView, to alpha: CGFloat, animated: Bool) {
        let shown = part.layer?.presentation()?.opacity ?? Float(part.alphaValue)
        guard part.alphaValue != alpha else {
            return
        }
        part.alphaValue = alpha
        guard let layer = part.layer else {
            return
        }
        layer.removeAnimation(forKey: Self.fadeKey)
        guard animated else {
            return
        }
        let fade = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
        fade.fromValue = shown
        fade.toValue = Float(alpha)
        fade.duration = Self.crossFade
        fade.timingFunction = CAMediaTimingFunction(name: .default)
        ReachableHover.holdFirstFrame(fade)
        layer.add(fade, forKey: Self.fadeKey)
    }

    /// The direction changed: the caret and the name take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            chevron.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// Frames the caret and the icon, the name and the buttons in the bottom 28 pt, from the leading edge.
    package override func layout() {
        super.layout()
        guard let header else {
            return
        }
        let parts: [NSView] = [chevron, icon, label, addButton, browseButton, moreButton]
        mirrored.begin(parts)
        defer { mirrored.end(parts, LayoutMirror(self)) }
        let gap = header.first ? 0 : FabricMetric[.listSectionGap]
        let pitch = bounds.height - gap
        let centreY = gap + pitch / 2
        let side = SectionCaretView.side
        let centreX = FabricMetric[.listChevronCentre]
        chevron.frame = NSRect(x: centreX - side / 2, y: (centreY - side / 2).rounded(), width: side, height: side)
        let glyph = icon.glyphSize
        icon.frame = NSRect(x: centreX - glyph.width / 2, y: centreY - glyph.height / 2, width: glyph.width, height: glyph.height)
        // The buttons fill the heading's trailing slot as a row's trailing items fill its own: the last ends where a
        // count pill would, 8 inside the plate, as Slack's do.
        let buttonSide = IconButtonShape.sectionHeading.side
        var trailing = bounds.maxX - FabricMetric[.listTrailingInset]
        for button in [moreButton, browseButton, addButton] where !button.isHidden {
            button.frame = NSRect(x: trailing - buttonSide, y: centreY - buttonSide / 2, width: buttonSide, height: buttonSide)
            trailing = button.frame.minX - FabricMetric[.listTrailingGap]
        }
        let end = shownButtons.first?.frame.minX ?? bounds.width - FabricMetric[.listTrailingInset]
        let x = FabricMetric[.listSectionLabel] - SidebarRowMetrics.labelPadding
        label.sizeToFit()
        label.frame = NSRect(
            x: x, y: (centreY - label.frame.height / 2).rounded(), width: min(label.frame.width, max(end - x, 0)), height: label.frame.height)
    }

    /// The hover plate behind the header's line, and the focus ring on it while the header holds the keyboard cursor.
    package override func drawBackground(in dirtyRect: NSRect) {
        guard hovered || keyboardFocused, let plate else {
            return
        }
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        if hovered {
            plate.drawFill(sidebarPalette.color(.listHover, in: appearance))
        }
        if keyboardFocused {
            plate.drawFocus(sidebarPalette.color(.listFocusRing, in: appearance))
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

    /// The +: New Group or Room for the rooms section, New Message for direct messages, through the responder chain as
    /// the File menu sends them.
    @objc private func addClicked(_ sender: NSButton) {
        guard let action = header?.section.headingAdd else {
            return
        }
        action.send(from: sender)
    }

    /// Browse: the public room directory, as the Add rooms row's Browse sends it.
    @objc private func browseClicked(_ sender: NSButton) {
        FabricMenuAction.browsePublicRooms.send(from: sender)
    }

    /// More actions: the section's menu as Slack's menu card over the button's trailing part; the buttons stay shown
    /// until it closes.
    @objc private func moreClicked(_ sender: NSButton) {
        guard let header, let menu = sectionMenu(header) else {
            return
        }
        let card = MenuCard.show(menu, from: moreButton, placement: .besideTrailing) { [weak self] _ in
            self?.menuShown = false
            self?.applyLook(animated: false)
        }
        menuShown = card != nil
        applyLook(animated: false)
    }

    /// Forgets the header before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        header = nil
        hovered = false
        keyboardFocused = false
        menuShown = false
        hasMenu = false
        onToggle = { _ in }
        sectionMenu = { _ in nil }
        addButton.isHidden = true
        browseButton.isHidden = true
        moreButton.isHidden = true
    }
}

/// A section heading's icon at rest: a Slack glyph at its 0.8 scale (`SlackGlyph.sectionIconScale`) in the name's
/// colour, nothing for a section without one.
final class SectionIconView: NSView {
    /// The glyph, nil for a section without an icon.
    var glyph: SlackGlyph? {
        didSet { if glyph != oldValue { needsDisplay = true } }
    }
    /// The ink's colour, the name's.
    var colour: NSColor? {
        didSet { needsDisplay = true }
    }

    /// The glyph's size as drawn, zero without one.
    var glyphSize: CGSize {
        guard let glyph else {
            return .zero
        }
        return CGSize(width: glyph.size.width * SlackGlyph.sectionIconScale, height: glyph.size.height * SlackGlyph.sectionIconScale)
    }

    /// An empty icon.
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

    /// Clicks reach the header.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The glyph filling the bounds.
    override func draw(_ dirtyRect: NSRect) {
        guard let glyph, let colour, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        colour.setFill()
        colour.setStroke()
        glyph.draw(in: context, rect: bounds)
    }
}

extension SidebarSectionID {
    /// Slack's icon for the section's heading, shown at rest: Channels for the rooms, Direct messages, Starred for the
    /// favourites; none for the sections Slack has no heading icon for, whose caret always shows.
    var headingIcon: SlackGlyph? {
        switch self {
        case .rooms: .channelSection
        case .directMessages: .directMessagesSection
        case .favourites: .starSection
        case .invitations, .userTag, .subspace, .lowPriority: nil
        }
    }

    /// The command the heading's + sends: New Group or Room for the rooms, New Message for direct messages, as Slack's
    /// Channels + creates a channel and its Direct messages + opens a message; nil for a section with no +.
    var headingAdd: FabricMenuAction? {
        switch self {
        case .rooms: .newGroupOrRoom
        case .directMessages: .newMessage
        case .invitations, .favourites, .userTag, .subspace, .lowPriority: nil
        }
    }
}

/// The list header ([C32 List header], DESIGN.md 3.4.2, 3.5.5): the scope's name in 18 pt Black `listTextUnread` 16 pt
/// inside the pane's rim, as Slack's workspace name: in the whole account the account's server (Slack's workspace) and
/// in a space the space's name, each with Slack's thin chevron 5.5 pt after its cell, the name and chevron one
/// button that opens the account menu or the space menu; a space's topic under it; in the DMs view the view's name with
/// no chevron and the Unread switch with its label on its line, trailing. It uses the rail's short title when the full
/// name won't fit. Filter and New Message are trailing, Slack's 28 x 28 pt plain glyph buttons in `listText`, 6 pt
/// apart, 8 pt from the trailing edge, centred on the name row, with `listHover` fills on hover: Filter is Slack's gear,
/// which opens the Filter and sort card where Slack finds unread conversations, and New Message its compose glyph.
/// While a filter is on, the gear draws in `listTextUnread` and its tooltip and label name the filter.
package final class ListHeaderView: NSView {
    /// Text, compose and the Unread switch follow the pane's scoped colors.
    package var sidebarPalette = SidebarPalette.workspace {
        didSet {
            guard sidebarPalette != oldValue else { return }
            unreadSwitch.sidebarPalette = sidebarPalette
            scopeButton.sidebarPalette = sidebarPalette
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
    /// The Filter button (C32): Slack's gear in `listText`, `listTextUnread` while a filter is on, on a `listHover` plate
    /// while hovered.
    package let filter = IconButton(image: nil, label: "")
    /// The New Message button, as Filter.
    package let newMessage = IconButton(image: nil, label: "")
    /// Whether a filter is on.
    package private(set) var filterOn = false
    /// The DMs view's Unread switch (3.5.5), bound to the window's Unread filter: Slack's own switch.
    package let unreadSwitch = ListSwitch()
    /// The switch's label.
    private let switchLabel = RowLabel()
    /// What the header shows.
    package private(set) var content = ListHeaderContent(title: "", topic: nil, filter: nil)
    /// Whether the header tops a rail peek card: over the DMs list, Slack's smaller title and no New Message.
    package var isPeek = false {
        didSet {
            guard isPeek != oldValue else { return }
            show(content)
        }
    }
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
        // The switch's name is its caption, so VoiceOver and Voice Control use the word the header shows.
        unreadSwitch.setVoiceOverLabel(L10n.listFilterUnreads())
        unreadSwitch.toolTip = L10n.a11yUnreadOnly()
        switchLabel.stringValue = L10n.listFilterUnreads()
        // The caption is part of the switch, as a titled macOS switch's title is: a click on it, acting on release,
        // flips the switch (B-117).
        switchLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(captionClicked(_:))))
        name.setVoiceOverElement(true)
        name.setVoiceOverRole(.staticText)
        topic.setVoiceOverElement(true)
        newMessage.slackTooltip = SlackTooltip(L10n.tooltipNewMessage())
        newMessage.setVoiceOverLabel(L10n.tooltipNewMessage())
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

    /// The header's height: 66 pt with a space's topic on a second line, 50 pt without (the DMs view's Unread switch
    /// sits on the title's line).
    package var height: CGFloat {
        if peeks { return Self.peekHeight }
        let heights = MetricToken.listHeader.numbers
        return content.topic == nil ? heights[1] : heights[0]
    }

    /// A peek card's header height, Slack's.
    static let peekHeight: CGFloat = 44
    /// A peek card's title baseline from the header's top, its line centred in the header as Slack's.
    static let peekBaseline: CGFloat = 28

    /// Whether it draws as the DMs peek card's header.
    package var peeks: Bool {
        isPeek && content.kind == .directMessages
    }

    /// The title's text role.
    private var titleRole: TextRole {
        peeks ? .peekTitle : .listScopeName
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
        newMessage.isHidden = peeks
        unreadSwitch.isHidden = content.kind != .directMessages
        switchLabel.isHidden = unreadSwitch.isHidden
        unreadSwitch.state = content.unread ? .on : .off
        filterOn = content.filter != nil
        let action = L10n.tooltipManageSidebar()
        let currentFilter = content.filter.map { L10n.listFilterOn(filter: $0) }
        filter.slackTooltip = SlackTooltip(action, subtitle: currentFilter)
        filter.setVoiceOverLabel([action, currentFilter].compactMap { $0 }.joined(separator: ", "))
        restyle()
    }

    /// Applies fonts and colours.
    private func restyle() {
        styleButtons()
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        let titleInk = sidebarPalette.color(.listTextUnread, in: appearance)
        let titleStyle = FabricFont.attributes(titleRole).merging([.foregroundColor: titleInk]) { _, ink in ink }
        let style = SidebarHeaderLayout.Style(
            title: titleStyle, topic: (FabricFont.font(.listScopeTopic), sidebarPalette.color(.listMeta, in: appearance)),
            unread: (FabricFont.font(.listSwitchLabel), sidebarPalette.color(content.unread ? .listTextUnread : .listText, in: appearance)),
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
            leading: FabricMetric[.listHeaderLeading], trailing: FabricMetric[.listHeaderTrailing], baseline: peeks ? Self.peekBaseline : FabricMetric[.listTitleBaseline],
            button: CGSize(width: button[0], height: button[1]))
        let ascent = FabricFont.font(titleRole).ascender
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
            unread: unreadSwitch.isHidden ? nil : (switchLabel.frame.size, ListSwitch.size))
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
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { needsDisplay = true } }
    }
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
        let appearance = sidebarPalette.appearance(effectiveAppearance)
        SidebarHeaderLayout.applyHover(
            to: self, hovered: hovered, fill: sidebarPalette.color(.listHover, in: appearance), radius: RoomListRowView.pillRadius(.compact))
    }

    /// Opens the scope's menu under the button.
    package override func mouseDown(with event: NSEvent) {
        _ = accessibilityPerformPress()
    }

    /// The scope menu's width, Slack's workspace menu's.
    static let menuWidth: CGFloat = 320
    /// How far the menu's leading edge stands out before the button's.
    static let menuLead: CGFloat = 18.5
    /// The menu's gap under the button.
    static let menuDrop: CGFloat = 10.75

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
        // Slack's opaque, wider menu card, opening out past the name's leading edge (A67: the system's glass menu showed
        // the list's names through its rows).
        let frame = convert(bounds, to: nil)
        let corner = NSPoint(x: frame.minX - Self.menuLead, y: frame.minY - Self.menuDrop)
        return MenuCard.show(menu, from: self, placement: .at(corner), least: Self.menuWidth) != nil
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

/// The DMs view's Unread switch, Slack's own (sidebar/011, 031, 032): a 28 x 18 pt capsule. Off, its 1 pt outline and
/// its 12 pt knob at the leading end are `listText` on the pane; on, the capsule fills with `listSelected`, the selected
/// row's pill, and the knob in `listSelectedText` sits at the trailing end, as Slack's switch takes its theme's
/// selection colour. Never the system's glass switch. A click or VoiceOver's press flips it and sends its action.
package final class ListSwitch: NSControl, PointerHoverable {
    /// Only highlight when the switch itself would receive the click.
    private let pointerHover = PointerHover(animates: false)
    /// The knob's travel between the two endpoints. A rapid second press starts where the first left off.
    private var travel: (source: DisplayLinkFrameSource, start: TimeInterval, from: CGFloat)?
    private var displayedX: CGFloat?

    package func pointerHoverChanged(_ hovered: Bool) {
        needsDisplay = true
    }


    /// The switch and its knob take their colors from the sidebar's destination.
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { needsDisplay = true } }
    }
    /// The switch's size.
    package static let size = SidebarHeaderLayout.switchSize
    /// The knob's diameter.
    package static let knob = SidebarHeaderLayout.switchKnob
    /// The on track in dark mode.
    private static let darkTrack = NSColor(srgbRed: 207 / 255, green: 161 / 255, blue: 222 / 255, alpha: 1)
    /// The on knob and ring in dark mode.
    private static let darkKnob = NSColor(srgbRed: 32 / 255, green: 2 / 255, blue: 33 / 255, alpha: 1)

    /// Whether the switch is on.
    package var state = NSControl.StateValue.off {
        didSet {
            if state != oldValue {
                travel = nil
                displayedX = nil
            }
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
        pointerHover.install(on: self)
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
        // Slack's dark switch turns lilac with a dark knob and ring when on.
        let slackDark = appearance.isDark && !appearance.isHighContrast
        let highlighted = isEnabled && pointerHover.isHovered
        let track = slackDark ? Self.darkTrack : sidebarPalette.color(.listSelected, in: appearance)
        var knob = knobFrame
        if let displayedX { knob.origin.x = displayedX }
        SidebarHeaderLayout.drawSwitch(
            in: bounds, knob: knob, isOn: state == .on, off: sidebarPalette.color(highlighted ? .listTextUnread : .listText, in: appearance),
            track: highlighted && slackDark ? track.blended(withFraction: 0.12, of: .white) ?? track : track,
            onKnob: slackDark ? Self.darkKnob : sidebarPalette.color(.listSelectedText, in: appearance), pressed: press.isPressed)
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

    /// Toggle the filter immediately. Only the knob travels, over Slack's 80 ms ease-in.
    private func flip() {
        guard isEnabled else { return }
        let from = displayedX ?? knobFrame.minX
        state = state == .on ? .off : .on
        if let window = FormKit.window(of: self), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let source = DisplayLinkFrameSource(window: window)
            displayedX = from
            travel = (source, CACurrentMediaTime(), from)
            source.connect { [weak self] in self?.moveKnob() }
            source.resume()
        }
        sendAction(action, to: target)
    }

    private func moveKnob() {
        guard let travel else { return }
        let fraction = (CACurrentMediaTime() - travel.start) / 0.08
        if fraction >= 1 {
            self.travel = nil
            displayedX = nil
        } else {
            displayedX = travel.from + (knobFrame.minX - travel.from) * fraction * fraction
        }
        needsDisplay = true
    }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        travel = nil
        displayedX = nil
        super.viewWillMove(toWindow: newWindow)
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The list header's icon buttons and what tests read of them.
extension ListHeaderView {
    /// Gives Filter Slack's gear and New Message Slack's compose glyph, each at the full size Slack draws its 20-unit
    /// icons in the header's 28 px buttons, both in the sidebar's colours.
    fileprivate func styleButtons() {
        let palette = sidebarPalette
        filter.image = SlackGlyph.gear.image(label: "")
        newMessage.image = SlackGlyph.compose.image(label: "")
        for button in [filter, newMessage] {
            let emphasised = button === filter && filterOn
            var colours = IconButton.colours(
                ink: { palette.color(emphasised ? .listTextUnread : .listText, in: palette.appearance($0)) },
                hover: { palette.color(.listHover, in: palette.appearance($0)) })
            // Slack's header glyphs brighten to its near-white under the pointer.
            colours.hoverInk = NSColor(name: nil) { palette.color(.listTextUnread, in: palette.appearance($0)) }
            button.colours = colours
        }
    }

    /// The drawn ink of `button`'s glyph, in points (tests read it back).
    package func symbolInk(of button: IconButton) -> CGRect? {
        button.image.flatMap(SymbolInk.bounds(of:))
    }
}

/// The sidebar's find field in Fabric's type, glyphs and sidebar colours.
extension SidebarFindField {
    /// The field with the 13 pt find text, Slack's lines-and-magnifier glyph and the clear button's filled circle.
    package static func sidebar() -> SidebarFindField {
        let field = SidebarFindField(
            font: FabricFont.font(.listFind), findGlyph: SlackGlyph.findField.image(label: ""),
            clearGlyph: FabricSymbol.image(SymbolUse(.xmarkCircleFill, SidebarFindFieldMetrics.clearGlyph, .bold)),
            clearLabel: L10n.listFindClear()
        ) { native in
            palette(.workspace, in: native)
        }
        field.screenFrame = { view, rect in
            FormKit.window(of: view).map { $0.convertToScreen(view.convert(rect, to: nil)) }
        }
        return field
    }

    /// The field's colours on a pane `palette` paints: Slack's themed field, its text in `listTextUnread`, its
    /// placeholder in `listText`, its fill and edge in `listField` and `listFieldEdge`, and its focus ring and halo in
    /// Slack's highlight blue whatever the theme.
    package static func palette(_ palette: SidebarPalette, in native: NSAppearance) -> Palette {
        let appearance = palette.appearance(native)
        return Palette(
            text: palette.color(.listTextUnread, in: appearance), placeholder: palette.color(.listText, in: appearance),
            fill: palette.color(.listField, in: appearance), edge: palette.color(.listFieldEdge, in: appearance),
            ring: FabricColor.resolved(.listFindRing, in: appearance).color, halo: FabricColor.resolved(.listFindHalo, in: appearance).color)
    }
}
