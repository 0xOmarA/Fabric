public import AppKit

/// The stable identity, label and availability of one item in a tab or segmented selector.
package struct StripItem {
    /// The selection identifier supplied by the host.
    package let id: String
    /// The visible title and its spoken name.
    package let title: String
    /// The optional decorative symbol before the title.
    package let image: NSImage?
    /// Whether the host can open this section.
    package let isEnabled: Bool
    /// A passive count alongside the title, where the host uses one.
    package let count: Int
    /// A passive dot for unread items the host does not represent as a count.
    package let showsDot: Bool
    /// The complete title read by Accessibility.
    package let accessibilityTitle: String

    /// Describes an item in the strip's displayed order.
    package init(
        id: String, title: String, image: NSImage? = nil, isEnabled: Bool = true,
        count: Int = 0, showsDot: Bool = false, accessibilityTitle: String? = nil
    ) {
        self.id = id
        self.title = title
        self.image = image
        self.isEnabled = isEnabled
        self.count = count
        self.showsDot = showsDot && count == 0
        self.accessibilityTitle = accessibilityTitle ?? title
    }
}

/// Resolves an available selection by its identity, independent of an item's index after reuse.
package struct StripSelection {
    /// The items in visual and keyboard order.
    package let items: [StripItem]
    /// The available current selection.
    package private(set) var selected: String?

    /// Starts from a host selection, discarding an ID which is absent or unavailable.
    package init(_ items: [StripItem], selected: String?) {
        self.items = items
        self.selected = items.first(where: { $0.id == selected && $0.isEnabled })?.id
    }

    /// Changes the selection if the requested item is available and different.
    package mutating func select(_ id: String) -> Bool {
        guard id != selected, items.contains(where: { $0.id == id && $0.isEnabled }) else {
            return false
        }
        selected = id
        return true
    }

    /// Finds the next enabled tab in either direction at the current focus stop.
    package func adjacent(to id: String, forward: Bool) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        if forward {
            return items.dropFirst(index + 1).first(where: \.isEnabled)?.id
        }
        return items.prefix(index).reversed().first(where: \.isEnabled)?.id
    }
}

/// A native single-selection strip. AppKit owns its individual segments, focus and keyboard interaction.
open class SegmentedControlView: NSSegmentedControl {
    /// The host window's Keyboard Navigation policy, when supplied.
    package var keyboardNavigation: (() -> Bool)?
    /// The current selection and its stable identities.
    private var selection = StripSelection([], selected: nil)
    /// Opens the chosen section.
    private var choose: (String) -> Void = { _ in }

    /// A native segment strip ready to bind to available sections.
    package init(style: NSSegmentedControl.Style = .automatic) {
        super.init(frame: .zero)
        segmentStyle = style
        trackingMode = .selectOne
        target = self
        action = #selector(commit(_:))
    }

    /// Segment strips are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Installs items and selection without dispatching an action to the host.
    package func show(_ items: [StripItem], selected: String?, onChoice: @escaping (String) -> Void) {
        selection = StripSelection(items, selected: selected)
        choose = onChoice
        segmentCount = items.count
        for (index, item) in items.enumerated() {
            setLabel(item.title, forSegment: index)
            setImage(item.image, forSegment: index)
            setEnabled(item.isEnabled, forSegment: index)
        }
        updateSelectedSegment()
    }

    /// Forwards native selection only when it still names an available item.
    @objc private func commit(_ sender: Any?) {
        guard isEnabled, selection.items.indices.contains(selectedSegment) else {
            return
        }
        let id = selection.items[selectedSegment].id
        if selection.select(id) {
            choose(id)
        } else {
            updateSelectedSegment()
        }
    }

    /// Restores the committed selection if the platform delivered a stale or disabled index.
    private func updateSelectedSegment() {
        selectedSegment = selection.items.firstIndex(where: { $0.id == selection.selected }) ?? -1
    }

    /// Preserves the host's key admission where it supplies a Keyboard Navigation setting.
    override public var acceptsFirstResponder: Bool {
        isEnabled && (keyboardNavigation?() ?? super.acceptsFirstResponder)
    }

    /// Disabled or hidden strips have no key stop.
    override public var canBecomeKeyView: Bool {
        acceptsFirstResponder && !isHiddenOrHasHiddenAncestor
    }
}

/// The measured text and underline geometry of the C35 and Settings tab strip.
package struct TabStripStyle {
    /// The native title font of the placement.
    package let font: NSFont
    /// The space between neighboring title faces.
    package let spacing: CGFloat
    /// The space between its title and underline.
    package let underlineGap: CGFloat
    /// The line's height.
    package let underlineHeight: CGFloat
    /// The line's rounded end radius.
    package let underlineRadius: CGFloat
    /// The C35 distance from a decorative symbol to its title.
    package let glyphGap: CGFloat
    /// The font of a count read as plain text after the title, as Slack's page tabs do; nil draws a badge.
    package let countFont: NSFont?
    /// The room on each side inside a tab, which its underline spans, as Slack's padded page tabs.
    package let padding: CGFloat
    /// The room above a tab's title inside the tab.
    package let topPadding: CGFloat
    /// Space for a changing unread indicator without moving the next tab.
    package let badgeSpace: CGFloat

    /// Applies an existing tab placement's title and underline measurements.
    package init(
        font: NSFont, spacing: CGFloat, underlineGap: CGFloat, underlineHeight: CGFloat, underlineRadius: CGFloat, glyphGap: CGFloat = 6,
        countFont: NSFont? = nil, padding: CGFloat = 0, topPadding: CGFloat = 0, badgeSpace: CGFloat = 0
    ) {
        self.countFont = countFont
        self.padding = padding
        self.topPadding = topPadding
        self.badgeSpace = badgeSpace
        self.font = font
        self.spacing = spacing
        self.underlineGap = underlineGap
        self.underlineHeight = underlineHeight
        self.underlineRadius = underlineRadius
        self.glyphGap = glyphGap
    }
}

/// The current tab title and underline roles.
package struct TabStripColours {
    /// An unselected title.
    package let rest: NSColor
    package let selected: NSColor
    /// The line beneath the selected title.
    package let underline: NSColor

    /// Optional hover surface for padded tabs.
    package let hover: NSColor?
    package let badge: CountBadgeColours?

    /// Resolves the strip's roles in the effective appearance.
    package init(rest: NSColor, selected: NSColor, underline: NSColor, hover: NSColor? = nil, badge: CountBadgeColours? = nil) {
        self.badge = badge
        self.hover = hover
        self.rest = rest
        self.selected = selected
        self.underline = underline
    }
}

/// A native tab group whose child controls own their names, values, focus and actions.
package final class TabStripView: ProgrammaticView {
    /// The live tab views keyed by the same IDs used for selection.
    private var tabs: [String: StripTabButton] = [:]
    /// Only a host with an overflow menu limits the visible strip.
    private var fittedWidth: CGFloat?
    /// The current available sections and chosen ID.
    private var selection = StripSelection([], selected: nil)
    /// The placement's measured title and underline.
    private var style: TabStripStyle
    /// Resolves tab colours in the current appearance.
    private var colours: (NSAppearance) -> TabStripColours
    /// Lets the host route arrows through its window's key loop.
    package var moveFocus: (NSView) -> Void = { _ in }
    /// Opens the selected section.
    private var choose: (String) -> Void = { _ in }

    /// Settings can open another local pane on the click that brings its window forward.
    package var reach = ActionButtonReach.native
    /// Settings keeps its existing Tab focus traversal and activation; the conversation strip also handles arrows.
    package var allowsArrowSelection = true
    /// Settings can defer the requested choice while confirming departure from an edited form.
    package var selectionFollowsHost = false
    /// A filtered page can use a second press of its tab to show the whole view.
    package var acceptsReselection = false
    /// A host can share its cursor across the controls mounted in its window.
    package var pointerChanged: ((Bool, AnyObject) -> Void)? {
        didSet { shareHostPointer() }
    }

    /// Hands the host's pointer callback to every tab.
    private func shareHostPointer() {
        for tab in tabs.values {
            tab.observePointer(pointerChanged)
        }
    }

    /// Takes a new font and spacing; the tabs are rebuilt at the next `show`.
    package func setStyle(_ style: TabStripStyle) {
        self.style = style
        for tab in tabs.values {
            tab.removeFromSuperview()
        }
        tabs.removeAll()
        needsLayout = true
    }

    /// Re-resolves the tab palette when the SwiftUI form's contrast preference changes.
    package func setColours(_ colours: @escaping (NSAppearance) -> TabStripColours) {
        self.colours = colours
        for tab in tabs.values {
            tab.setColours(colours)
        }
    }

    /// A tab group with a measured title and underline.
    package init(style: TabStripStyle, colours: @escaping (NSAppearance) -> TabStripColours) {
        self.style = style
        self.colours = colours
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
    }

    /// Updates tab content in place, keeping the active key stop for stable IDs.
    package func show(_ items: [StripItem], selected: String?, onChoice: @escaping (String) -> Void) {
        let ids = Set(items.map(\.id))
        for id in Array(tabs.keys) where !ids.contains(id) {
            tabs.removeValue(forKey: id)?.removeFromSuperview()
        }
        selection = StripSelection(items, selected: selected)
        choose = onChoice
        for item in items {
            let id = item.id
            let tab = tabs[id] ?? addTab(id)
            tab.reach = reach
            tab.show(item, selected: selection.selected == id)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// The visible native tabs in reading order, also used when the host builds its key loop.
    package var buttons: [NSButton] {
        selection.items.compactMap { tabs[$0.id] }
    }

    /// Keep the first view available as a way back. A long selected name
    /// takes the remaining width and the other views stay in the menu.
    package func fitTabs(in width: CGFloat) {
        fittedWidth = width
        let selected = selection.selected.flatMap { tabs[$0] }
        let ordered = buttons
        var remaining = width
        if let selected { remaining -= selected.intrinsicContentSize.width + style.spacing }
        for tab in ordered {
            if tab === selected {
                tab.isHidden = width <= 0
                continue
            }
            let tabWidth = tab.intrinsicContentSize.width
            let keepsFirst = tab === ordered.first && tabWidth + style.spacing <= width / 2
            tab.isHidden = !keepsFirst && tabWidth > remaining
            if !tab.isHidden { remaining -= tabWidth + style.spacing }
        }
        needsLayout = true
    }

    /// The summed title widths and the existing measured spacing.
    override package var intrinsicContentSize: NSSize {
        measuredSize()
    }

    /// Returns the current measured strip bounds.
    private func measuredSize() -> CGSize {
        let sizes = buttons.map(\.intrinsicContentSize)
        let width = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * style.spacing
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    /// Places the existing views in the same order as their selected semantics.
    override package func layout() {
        super.layout()
        var x = bounds.minX
        for tab in buttons where !tab.isHidden {
            var size = tab.intrinsicContentSize
            if let fittedWidth {
                let available = max(0, fittedWidth - x)
                let help = size.width > available ? tab.title : nil
                if tab.toolTip != help { tab.toolTip = help }
                size.width = min(size.width, available)
            }
            tab.frame = CGRect(origin: CGPoint(x: x, y: bounds.minY), size: size)
            x += size.width + style.spacing
        }
    }

    /// Installs a native tab once for its stable identity.
    private func addTab(_ id: String) -> StripTabButton {
        let tab = StripTabButton(style: style, colours: colours)
        tab.choose = { [weak self] in self?.select(id) }
        tab.move = { [weak self] forward in
            guard let self, allowsArrowSelection else { return false }
            return selectAdjacent(to: id, forward: forward)
        }
        tab.observePointer(pointerChanged)
        tabs[id] = tab
        addSubview(tab)
        return tab
    }

    /// Requests or shows the choice according to the host's selection policy.
    private func select(_ id: String) {
        if selectionFollowsHost || (acceptsReselection && selection.selected == id) {
            if selection.items.contains(where: { $0.id == id && $0.isEnabled }) { choose(id) }
            return
        }
        let previous = selection.selected
        guard selection.select(id) else {
            return
        }
        if let previous {
            tabs[previous]?.setSelected(false)
        }
        tabs[id]?.setSelected(true)
        choose(id)
    }

    /// A tab can move to the next available tab with the arrow keys.
    private func selectAdjacent(to id: String, forward: Bool) -> Bool {
        guard let next = selection.adjacent(to: id, forward: forward), let tab = tabs[next] else {
            return false
        }
        select(next)
        // A hidden destination must become a keyboard stop before the host
        // replaces the old pane. Otherwise the next arrow goes to overflow.
        if tab.isHidden, !selectionFollowsHost { fitTabs(in: bounds.width) }
        if !tab.isHidden { moveFocus(tab) }
        return true
    }
}

/// An underlined native tab, retaining AppKit's accessible activation.
private final class StripTabButton: ActionButtonView {
    /// The measured face.
    private let style: TabStripStyle
    /// The current palette in the button's appearance.
    private var colours: (NSAppearance) -> TabStripColours
    /// Installed when the tab joins a strip.
    var choose: () -> Void = {}
    /// Sends an arrow key to the owning strip.
    var move: (Bool) -> Bool = { _ in false }
    /// Whether the current section belongs to this tab.
    private var selected = false
    /// The passive hover region of a tab hosted in a window that shares its cursor.
    private let hoverRegion = ControlHoverView(frame: .zero)
    /// A count uses the library's passive badge and the tab's spoken title.
    private var badge: CountBadgeView?
    /// Whether the current mark paints a dot instead of digits.
    private var showsDot = false
    private let badgeGap: CGFloat = 6
    private var badgeWidth: CGFloat {
        if style.badgeSpace > 0 { return style.badgeSpace }
        return badge.map { $0.fittingSize.width + badgeGap } ?? countWidth
    }
    /// The count drawn as text after the title, for a style with a `countFont`.
    private var textCount: NSAttributedString?
    /// The gap before a text count.
    private let textCountGap: CGFloat = 4
    /// The room a text count takes after the title.
    private var countWidth: CGFloat { textCount.map { textCountGap + $0.size().width } ?? 0 }
    /// Whether the shared cursor is installed over this native button.
    private var hostPointerChanged: ((Bool, AnyObject) -> Void)?

    /// Installs a tab as a native button.
    init(style: TabStripStyle, colours: @escaping (NSAppearance) -> TabStripColours) {
        self.style = style
        self.colours = colours
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
        target = self
        action = #selector(pressed(_:))
        hoverRegion.frame = bounds
        hoverRegion.autoresizingMask = [.width, .height]
        hoverRegion.clipsToBounds = true
        hoverRegion.changed = { [weak self] inside, region in
            self?.needsDisplay = true
            self?.hostPointerChanged?(inside, region)
        }
        addSubview(hoverRegion)
    }

    /// Tabs are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Installs the new appearance resolver on the same button.
    func setColours(_ colours: @escaping (NSAppearance) -> TabStripColours) {
        self.colours = colours
        needsDisplay = true
    }

    /// Uses the host's cursor tracker when supplied, preserving the native cursor rectangle otherwise.
    func observePointer(_ change: ((Bool, AnyObject) -> Void)?) {
        hostPointerChanged = change
        discardCursorRects()
        if change == nil { resetCursorRects() }
    }

    /// Refreshes the native label and selection over the same AppKit identity.
    func show(_ item: StripItem, selected: Bool) {
        title = item.title
        image = item.image
        cell?.setAccessibilityLabel(item.accessibilityTitle)
        setAccessibilityLabel(item.count > 0 || item.showsDot || item.accessibilityTitle != item.title ? item.accessibilityTitle : nil)
        isEnabled = item.isEnabled
        hoverRegion.enabled = item.isEnabled
        setSelected(selected)
        showBadge(item.count, dot: item.showsDot)
    }

    /// Updates the shared badge without replacing the native tab or its focus stop.
    private func showBadge(_ count: Int, dot: Bool) {
        showsDot = dot
        if let font = style.countFont {
            textCount = count > 0 ? NSAttributedString(string: String(count), attributes: [.font: font]) : nil
            invalidateIntrinsicContentSize()
            needsDisplay = true
            return
        }
        guard count > 0 || dot else {
            badge?.removeFromSuperview()
            badge = nil
            return
        }
        let mark = badge ?? CountBadgeView(style: .hidden) { [weak self] appearance in
            guard let self else { return CountBadgeColours(fill: .clear, ink: .labelColor) }
            let palette = self.colours(appearance)
            if let badge = palette.badge { return badge }
            return CountBadgeColours(
                fill: self.showsDot ? palette.underline : (self.selected ? palette.underline.withAlphaComponent(0.18) : .clear),
                ink: self.selected ? palette.selected : palette.rest)
        }
        if badge == nil { addSubview(mark) }
        badge = mark
        if dot {
            mark.show(style: .dot)
        } else {
            let font = NSFontManager.shared.convert(style.font, toSize: max(10, style.font.pointSize - 1))
            let value = CountBadgeText(count > 99 ? "99+" : String(count), font: font)
            mark.show(style: .notification(height: 16, minimumWidth: 16, padding: 4), digits: value)
        }
        needsLayout = true
    }

    /// Sets the selection in both the visual face and the accessible cell.
    func setSelected(_ selected: Bool) {
        self.selected = selected
        cell?.setAccessibilitySelected(selected)
        setAccessibilitySelected(selected)
        needsDisplay = true
    }

    /// The visible text's attributes.
    private var titleAttributes: [NSAttributedString.Key: Any] {
        [.font: style.font]
    }

    /// The visible title plus the line slot, with the same geometry for all selections.
    override var intrinsicContentSize: CGSize {
        measuredSize()
    }

    /// Bottom-up coordinates keep the underline next to the lower edge.
    override var isFlipped: Bool { false }

    /// An integral title line and underline region.
    private func measuredSize() -> CGSize {
        let size = NSAttributedString(string: title, attributes: titleAttributes).size()
        let width = size.width + titleStart + badgeWidth + style.padding
        // A padded tab keeps its fractional width, as Slack's tabs sit edge to edge.
        return CGSize(
            width: style.padding > 0 ? width : width.rounded(.up),
            height: max(size.height, image?.size.height ?? 0).rounded(.up) + style.underlineGap + style.underlineHeight + style.topPadding)
    }

    /// The heading remains at the first point when there is no symbol.
    private var titleStart: CGFloat {
        style.padding + (image.map { $0.size.width + style.glyphGap } ?? 0)
    }

    override func layout() {
        super.layout()
        guard let badge else { return }
        let size = badge.fittingSize
        let titleWidth = NSAttributedString(string: title, attributes: titleAttributes).size().width
        let foot = style.underlineHeight + style.underlineGap
        let x = min(titleStart + titleWidth + badgeGap, bounds.maxX - size.width - 2)
        badge.frame = CGRect(x: x, y: foot + (bounds.height - foot - style.topPadding - size.height) / 2,
                             width: size.width, height: size.height)
    }

    /// Paints the heading and one underline at the current selection.
    override func draw(_ dirtyRect: NSRect) {
        let colours = colours(effectiveAppearance)
        let hovered = isEnabled && (hoverRegion.inside || cell?.isHighlighted == true)
        if hovered, let fill = colours.hover {
            fill.setFill()
            // The bottom edge is shared with the underline. Round just the two top corners.
            let plate = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
            plate.append(NSBezierPath(rect: bounds.divided(atDistance: 8, from: .minYEdge).slice))
            plate.fill()
        }
        let ink = selected || hovered ? colours.selected : colours.rest
        var attributes = titleAttributes
        attributes[.foregroundColor] = ink
        let title = NSAttributedString(string: title, attributes: attributes)
        let lineSpace = style.underlineHeight + style.underlineGap
        let centre = bounds.minY + lineSpace + (bounds.height - lineSpace - style.topPadding) / 2
        let origin = CGPoint(x: titleStart, y: centre - title.size().height / 2)
        let available = max(0, bounds.width - titleStart - badgeWidth - style.padding)
        if title.size().width > available + 0.5 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingMiddle
            attributes[.paragraphStyle] = paragraph
            let rect = CGRect(origin: origin, size: CGSize(width: available, height: ceil(title.size().height)))
            (self.title as NSString).draw(in: rect, withAttributes: attributes)
        } else {
            title.draw(at: origin)
        }
        if let textCount {
            let count = NSMutableAttributedString(attributedString: textCount)
            count.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: count.length))
            count.draw(at: CGPoint(x: titleStart + title.size().width + textCountGap, y: centre - count.size().height / 2))
        }
        if let image {
            drawGlyph(image, at: CGPoint(x: style.padding, y: centre - image.size.height / 2), ink: ink)
        }
        if selected {
            colours.underline.setFill()
            let width = style.padding > 0 ? bounds.width : min(bounds.width, titleStart + title.size().width + badgeWidth)
            NSBezierPath(
                roundedRect: CGRect(x: 0, y: 0, width: width, height: style.underlineHeight),
                xRadius: style.underlineRadius, yRadius: style.underlineRadius).fill()
        }
    }

    /// Uses the same foreground role for a tab's title and its decorative symbol.
    private func drawGlyph(_ image: NSImage, at origin: CGPoint, ink: NSColor) {
        let tinted = NSImage(size: image.size, flipped: false) { @Sendable area in
            image.draw(in: area)
            ink.set()
            area.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// The tab palette follows the window's appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Exposes the visible state to direct accessibility queries on the native view.
    override func isAccessibilitySelected() -> Bool { selected }

    /// Keeps the pointed action in the same reach as the native click.
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled && hostPointerChanged == nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    /// Opens this tab through AppKit's native action.
    @objc private func pressed(_ sender: Any?) {
        if isEnabled {
            choose()
        }
    }

    /// The left arrow moves to the previous available tab.
    private static let previousKey: UInt16 = 123
    /// The right arrow moves to the next available tab.
    private static let nextKey: UInt16 = 124

    /// Coordinates arrow movement with the strip's selected state.
    override func keyDown(with event: NSEvent) {
        if isEnabled, event.keyCode == Self.previousKey || event.keyCode == Self.nextKey, move(event.keyCode == Self.nextKey) {
            return
        }
        super.keyDown(with: event)
    }
}
