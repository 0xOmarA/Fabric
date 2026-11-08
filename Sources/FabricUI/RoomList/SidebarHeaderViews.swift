package import AppKit
internal import FabricStrings

/// A section header row of the list pane ([C33 Section header], DESIGN.md 3.4.3): 28 pt, with 6 pt of space above
/// every section but the first; a 9.5 pt `chevron.down` (`chevron.right` when collapsed) centred 20 pt from the
/// pane's leading edge, then the name in 13 pt Semibold `listMeta` from x 30 (Favourites leads with `star` at x 30
/// and the name 8 pt after it). A click anywhere on it collapses or expands the section; it has no menu.
package final class SidebarSectionHeaderView: NSTableRowView {
    /// The disclosure chevron.
    private let chevron = DecorativeImageView()
    /// The section's symbol, when it has one.
    private let symbol = DecorativeImageView()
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
        didSet { if keyboardFocused != oldValue { needsDisplay = true } }
    }
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// The reuse identifier of section headers.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.section")

    /// An empty header.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(chevron)
        addSubview(symbol)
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

    /// The height of a header row: 28 pt, plus the 6 pt gap above every section but the first.
    nonisolated package static func height(first: Bool, listSize: ListSize = .medium) -> CGFloat {
        FabricMetric.listRowPitch(listSize) + (first ? 0 : FabricMetric[.listSectionGap])
    }

    /// The name as drawn (tests read it back).
    package var title: String {
        label.stringValue
    }

    /// The chevron's frame as laid out (tests read it back).
    package var chevronFrame: NSRect {
        chevron.frame
    }

    /// The name's frame as laid out (tests read it back).
    package var titleFrame: NSRect {
        label.frame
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
        let meta = FabricColor.resolved(.listMeta, in: appearance).color
        chevron.image = FabricSymbol.image(SymbolUse(header.collapsed ? .chevronRight : .chevronDown, 9.5, .semibold))
        chevron.contentTintColor = meta
        symbol.image = header.section == .favourites ? FabricSymbol.image(SymbolUse(.star, 13, .regular)) : nil
        symbol.contentTintColor = meta
        symbol.isHidden = symbol.image == nil
        label.font = FabricFont.font(.listSection, list: listSize)
        label.textColor = meta
        setAccessibilityLabel(
            header.collapsed
                ? L10n.a11yListSectionCollapsed(section: header.section.title, count: header.count)
                : L10n.a11yListSectionExpanded(section: header.section.title, count: header.count))
        setAccessibilityExpanded(!header.collapsed)
        needsLayout = true
        needsDisplay = true
    }

    /// Frames the chevron, the symbol and the name in the bottom 28 pt.
    package override func layout() {
        super.layout()
        guard let header else {
            return
        }
        let gap = header.first ? 0 : FabricMetric[.listSectionGap]
        let pitch = bounds.height - gap
        let centreY = gap + pitch / 2
        if let image = chevron.image {
            chevron.frame = NSRect(
                x: (FabricMetric[.listChevronCentre] - image.size.width / 2).rounded(), y: (centreY - image.size.height / 2).rounded(), width: image.size.width,
                height: image.size.height)
        }
        var x = FabricMetric[.listSectionLabel]
        if !symbol.isHidden, let image = symbol.image {
            symbol.frame = NSRect(x: x, y: (centreY - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height)
            x = symbol.frame.maxX + 8
        }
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
        let rect = NSRect(x: inset, y: gap + 1, width: max(bounds.width - 2 * inset, 0), height: max(bounds.height - gap - 2, 0))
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
        needsDisplay = true
    }

    /// The pointer left the header.
    package override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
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
}

/// The list header ([C32 List header], DESIGN.md 3.4.2, 3.5.5): the scope's name in 18 pt Heavy `listTextUnread` 16 pt
/// from the pane's leading edge, a space's topic under it (in the DMs view, the Unread switch with its label on that
/// line, trailing), and Filter and New Message trailing, 26 x 24 pt plain symbols
/// in `listText`, 4 pt apart, 12 pt from the trailing edge, centred on the name row, with `listHover` fills on hover.
/// While a filter is on, Filter shows `line.3.horizontal.decrease.circle.fill` in `listTextUnread` and its tooltip and
/// label name the filter, so the state is a shape as well as a fill.
package final class ListHeaderView: NSView {
    /// In a space scope, the button the name and its chevron make, which opens the space menu (C32).
    package let scopeButton = ListScopeButton()
    /// The space menu's chevron after the name, in a space scope; clicks pass through it to the button below.
    private let chevron = ClickThroughImageView()
    /// The scope's name.
    private let name = RowLabel()
    /// A space's topic.
    private let topic = RowLabel()
    /// The Filter button.
    package let filter = ListHeaderButton()
    /// The New Message button.
    package let newMessage = ListHeaderButton()
    /// The DMs view's Unread switch (3.5.5), bound to the window's Unread filter.
    package let unreadSwitch = NSSwitch()
    /// The switch's label.
    private let switchLabel = RowLabel()
    /// What the header shows.
    package private(set) var content = ListHeaderContent(title: "", topic: nil, filter: nil)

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
        chevron.setAccessibilityElement(false)
        unreadSwitch.controlSize = .mini
        unreadSwitch.setAccessibilityLabel(L10n.a11yUnreadOnly())
        unreadSwitch.toolTip = L10n.menuUnreadFilter()
        switchLabel.stringValue = L10n.menuUnreadFilter()
        name.setAccessibilityElement(true)
        name.setAccessibilityRole(.staticText)
        newMessage.symbol = .squareAndPencil
        newMessage.toolTip = L10n.menuNewMessage()
        newMessage.setAccessibilityLabel(L10n.menuNewMessage())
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
        scopeButton.isHidden = content.kind != .space
        chevron.isHidden = scopeButton.isHidden
        name.setAccessibilityElement(scopeButton.isHidden)
        scopeButton.setAccessibilityLabel(L10n.a11ySpaceMenu(space: content.title))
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
        filter.setAccessibilityLabel(label)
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
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 11, .semibold))
        chevron.contentTintColor = FabricColor.resolved(.listTextUnread, in: appearance).color
        switchLabel.font = FabricFont.font(.listSwitchLabel)
        switchLabel.textColor = FabricColor.resolved(.listText, in: appearance).color
        unreadSwitch.appearance = PaneTone.listPane(in: appearance).controlAppearance(contrast: appearance)
        needsLayout = true
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// Frames the name, the topic and the buttons.
    package override func layout() {
        super.layout()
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
        let chevronSide: CGFloat = chevron.isHidden ? 0 : 6 + (chevron.image?.size.width ?? 0)
        let titleEnd = leading + name.frame.width + chevronSide + 8
        if !unreadSwitch.isHidden {
            // The DMs view's switch sits on the title's line before New Message; its label shows while the title still
            // fits beside it, and gives way to the title in a narrow pane (the switch keeps the label as its tooltip).
            let size = unreadSwitch.fittingSize
            unreadSwitch.frame = NSRect(x: x - size.width, y: (nameCentre - size.height / 2).rounded(), width: size.width, height: size.height)
            switchLabel.sizeToFit()
            let labelStart = unreadSwitch.frame.minX - 6 - switchLabel.frame.width
            switchLabel.frame.origin = NSPoint(x: labelStart, y: (nameCentre - switchLabel.frame.height / 2).rounded())
            switchLabel.isHidden = titleEnd > labelStart
            controls = switchLabel.isHidden ? unreadSwitch.frame.minX : labelStart
        }
        titleTruncated = titleEnd > controls
        let nameWidth = min(name.frame.width, max(controls - 8 - leading - chevronSide, 0))
        name.frame = NSRect(x: leading, y: nameTop, width: nameWidth, height: name.frame.height)
        if !chevron.isHidden, let image = chevron.image {
            chevron.frame = NSRect(
                x: name.frame.maxX + 6, y: (nameCentre - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height)
            let padding: CGFloat = 4
            scopeButton.frame = NSRect(
                x: leading - padding, y: (nameCentre - button[1] / 2).rounded(), width: chevron.frame.maxX + padding - (leading - padding),
                height: button[1])
        }
        topic.sizeToFit()
        let topicFont = FabricFont.font(.listScopeTopic)
        topic.frame = NSRect(
            x: leading, y: (baseline + 20 - topicFont.ascender).rounded(), width: min(topic.frame.width, max(bounds.width - leading - 12, 0)),
            height: topic.frame.height)
    }
}

/// What the list header shows.
package struct ListHeaderContent: Equatable {
    /// The scope's or view's name ("Home", a space's name).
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
    /// The Home view of the whole account: Filter and New Message.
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

/// The list header's space name and chevron in a space scope (C32): one button with 4 pt of padding, a `listHover`
/// fill on hover (radius 6), that opens the space menu below itself.
package final class ListScopeButton: NSView {
    /// The space menu, built when the button is clicked; nil leaves the click without a menu.
    package var spaceMenu: () -> NSMenu? = { nil }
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

    /// Opens the space menu under the button.
    package override func mouseDown(with event: NSEvent) {
        _ = accessibilityPerformPress()
    }

    /// Takes keyboard focus from Tab and the key-view loop (3.4.10, C32), as the header's other buttons do.
    package override var acceptsFirstResponder: Bool {
        true
    }

    /// Space and Return open the space menu while the button has keyboard focus.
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

    /// Opens the space menu under the button (a click, or VoiceOver's press); a menu with no item to show is not
    /// opened.
    package override func accessibilityPerformPress() -> Bool {
        guard let menu = spaceMenu() else {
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

/// A list header button (C32): a 26 x 24 pt plain symbol in `listText` (`listTextUnread` while emphasised) with a
/// `listHover` fill on hover.
package final class ListHeaderButton: NSButton {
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

    /// Applies the symbol and its colour.
    private func restyle() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        image = FabricSymbol.image(SymbolUse(symbol, 15, .regular))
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
