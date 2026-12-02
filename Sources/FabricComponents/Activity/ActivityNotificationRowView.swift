package import AppKit

/// A reusable notification cell. The table owns focus, scrolling and source activation.
package final class ActivityNotificationRowView: NSTableCellView {
    private let avatar = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private let reason = NSImageView()
    private let sender = NSTextField(labelWithString: "")
    private let context = NSTextField(wrappingLabelWithString: "")
    private let preview = NSTextField(wrappingLabelWithString: "")
    private let timestamp = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let mark = NSButton(title: "", target: nil, action: nil)
    private let clear = NSButton(title: "", target: nil, action: nil)
    private let more = NSButton(title: "", target: nil, action: nil)
    private var row: ActivityFeedRow?
    private var density: ActivityFeedDensity = .detailed
    private var isCleared = false
    private var isSelecting = false
    private var hovered = false
    private var keyboardFocused = false
    private var tracking: NSTrackingArea?
    private var onAction: ((ActivityFeedAction) -> Void)?
    private var style: ActivityFeedStyle

    package init(style: ActivityFeedStyle = .system) {
        self.style = style
        super.init(frame: .zero)
        avatar.imageScaling = .scaleProportionallyUpOrDown
        avatar.wantsLayer = true
        avatar.layer?.masksToBounds = true
        reason.imageScaling = .scaleProportionallyDown
        initials.alignment = .center
        for view in [avatar, initials, reason, sender, context, preview, timestamp, stateLabel] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        for label in [sender, timestamp, stateLabel] {
            label.lineBreakMode = .byTruncatingTail
        }
        context.maximumNumberOfLines = 0
        context.lineBreakMode = .byWordWrapping
        context.cell?.wraps = true
        preview.cell?.truncatesLastVisibleLine = true
        for (button, action) in [(checkbox, #selector(check)), (mark, #selector(markRow)),
                                 (clear, #selector(clearRow)), (more, #selector(moreActions))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        checkbox.setAccessibilityLabel("Select notification")
        Self.icon(more, symbol: "ellipsis", label: "More actions")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    package required init?(coder: NSCoder) { nil }

    package override var isFlipped: Bool { true }

    // The reading column stays close to the identity even in a wide, undivided inbox.
    static let readingWidth = WorkspaceCollectionMetrics.detailedWidth
    private static let denseInlineWidth: CGFloat = 560
    private static let actionWidth: CGFloat = 24

    private static func isStacked(_ density: ActivityFeedDensity, width: CGFloat, scale: CGFloat) -> Bool {
        density == .detailed || width < denseInlineWidth || scale > 1.2
    }

    package static func height(for density: ActivityFeedDensity, scale: CGFloat) -> CGFloat {
        density == .detailed ? max(112, ceil(45 + 85 * scale)) : max(40, ceil(12 + 22 * scale))
    }

    /// Measures source identity at the same width and font as its on-screen label.
    static func height(for row: ActivityFeedRow, density: ActivityFeedDensity, style: ActivityFeedStyle, width: CGFloat) -> CGFloat {
        guard width > 0, isStacked(density, width: width, scale: style.scale) else {
            return height(for: density, scale: style.scale)
        }
        let detailed = density == .detailed
        let cardInsets = WorkspaceCollectionMetrics.inset * 2
        let textWidth = max(1, min(width, readingWidth) - (detailed ? 89 + cardInsets : 73))
        let sourceHeight = measure(row.context, font: style.font(13), width: textWidth)
        let senderHeight = lineHeight(style.senderFont ?? style.font(15, emphasized: row.unread > 0))
        let body = style.messageFont ?? style.font(15)
        let excerptHeight = measurePreview(row.preview, font: body, width: textWidth, density: density)
        let timeHeight = lineHeight(style.timeFont ?? style.font(12))
        return (detailed ? 27 : 18) + senderHeight + sourceHeight + excerptHeight + max(actionWidth, timeHeight)
    }

    private static func measure(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        // NSTextField's label cell reserves two points at each edge for its text.
        let size = CGSize(width: max(1, width - 4), height: .greatestFiniteMagnitude)
        let rect = (text as NSString).boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return max(lineHeight(font), ceil(rect.height) + 2)
    }

    private static func measurePreview(_ text: String, font: NSFont, width: CGFloat, density: ActivityFeedDensity) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = lineHeight(font)
        return density == .detailed ? min(2 * line, measure(text, font: font, width: width)) : line
    }

    /// Clears stale data whenever the table assigns the view to a different occurrence.
    package func show(
        _ row: ActivityFeedRow, density: ActivityFeedDensity, style: ActivityFeedStyle, cleared: Bool,
        selecting: Bool, focused: Bool, onAction: @escaping (ActivityFeedAction) -> Void
    ) {
        if self.row?.id != row.id { hovered = false }
        self.row = row
        self.density = density
        self.style = style
        isCleared = cleared
        isSelecting = selecting
        keyboardFocused = focused
        self.onAction = onAction
        applyText(row)
        applyActions(row)
        needsLayout = true
        needsDisplay = true
    }

    private func applyText(_ row: ActivityFeedRow) {
        sender.stringValue = row.sender
        context.stringValue = row.context
        preview.stringValue = row.preview
        timestamp.stringValue = row.time
        timestamp.toolTip = row.absoluteTime
        let unread = row.unread > 0
        let count = row.unread > 99 ? "99+" : String(row.unread)
        stateLabel.stringValue = row.status ?? (unread ? (row.unread == 1 ? "•" : count) : "")
        sender.font = style.senderFont ?? style.font(15, emphasized: unread)
        context.font = style.font(13)
        preview.font = style.messageFont ?? style.font(15)
        preview.maximumNumberOfLines = density == .detailed ? 2 : 1
        preview.lineBreakMode = density == .detailed ? .byWordWrapping : .byTruncatingTail
        timestamp.font = style.timeFont ?? style.font(12)
        stateLabel.font = timestamp.font
        sender.textColor = style.ink
        context.textColor = style.metadata
        preview.textColor = density == .dense && !unread ? style.metadata : style.ink
        timestamp.textColor = style.metadata
        stateLabel.textColor = unread ? style.accent : style.metadata
        avatar.image = row.avatar
        initials.stringValue = initialsOf(row.sender)
        initials.font = style.font(14 / max(1, style.scale), emphasized: true)
        initials.textColor = style.ink
        initials.isHidden = row.avatar != nil
        reason.image = row.reason
        reason.contentTintColor = style.metadata
        setAccessibilityLabel(row.spokenLabel)
        setAccessibilityIdentifier("activity-row-\(row.id)")
    }

    private func applyActions(_ row: ActivityFeedRow) {
        checkbox.state = row.checked ? .on : .off
        checkbox.setAccessibilityLabel(row.checked ? "Deselect notification" : "Select notification")
        let markTitle = row.unread > 0 ? "Mark as Read" : "Mark as Unread"
        let clearTitle = isCleared ? "Restore" : "Clear"
        Self.icon(mark, symbol: row.unread > 0 ? "checkmark" : "circle", label: markTitle)
        Self.icon(clear, symbol: isCleared ? "arrow.uturn.backward" : "archivebox", label: clearTitle)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: checkbox.accessibilityLabel() ?? "Select notification") { [weak self] in self?.check(); return self != nil },
            NSAccessibilityCustomAction(name: markTitle) { [weak self] in self?.markRow(); return self != nil },
            NSAccessibilityCustomAction(name: clearTitle) { [weak self] in self?.clearRow(); return self != nil },
            NSAccessibilityCustomAction(name: "More actions") { [weak self] in self?.moreActions(); return self != nil },
        ])
        updateActionVisibility()
    }

    private static func palette(_ style: ActivityFeedStyle, fill: NSColor? = nil) -> ActivityCard.Palette {
        ActivityCard.Palette(
            fill: fill ?? style.surface, border: style.border, hover: style.hover,
            selection: style.selection, focus: .keyboardFocusIndicatorColor, unread: style.accent)
    }

    private static func icon(_ button: NSButton, symbol: String, label: String) {
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func initialsOf(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    private func updateActionVisibility() {
        let actions = hovered || keyboardFocused
        checkbox.isHidden = !(actions || isSelecting || row?.checked == true)
        mark.isHidden = !actions || isCleared
        clear.isHidden = !actions
        more.isHidden = !actions
    }

    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    package override func mouseEntered(with event: NSEvent) { setHover(true) }
    package override func mouseExited(with event: NSEvent) { setHover(false) }

    private func setHover(_ inside: Bool) {
        hovered = inside
        updateActionVisibility()
        needsDisplay = true
    }

    /// The table supplies the current event target for mouse, keyboard and Accessibility.
    @objc private func check() {
        if let row { onAction?(.check(row.id, range: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)) }
    }

    @objc private func markRow() {
        if let row { onAction?(.mark(row.id, unread: row.unread == 0)) }
    }

    @objc private func clearRow() {
        if let row { onAction?(.clear(row.id)) }
    }

    @objc private func moreActions() {
        if let row { onAction?(.more(row.id)) }
    }

    package override func accessibilityPerformPress() -> Bool {
        guard let row else { return false }
        onAction?(.open(row.id))
        return true
    }

    package override func layout() {
        super.layout()
        let detailed = density == .detailed
        let card = detailed ? cardBounds : bounds
        let stacked = Self.isStacked(density, width: bounds.width, scale: style.scale)
        let inset = card.minX + (detailed ? 10 : 8)
        let edge = min(card.maxX, detailed ? Self.readingWidth : WorkspaceCollectionMetrics.denseWidth) - 10
        let side: CGFloat = detailed ? 36 : 24
        let picture = CGRect(x: inset + 22, y: stacked ? card.minY + 10 : card.midY - side / 2, width: side, height: side)
        place(checkbox, x: inset, y: picture.midY - 8, w: 16, h: 16)
        place(avatar, picture)
        let height = Self.lineHeight(preview.font ?? style.font(15))
        let initialsHeight = initials.font.map(Self.lineHeight) ?? height
        place(initials, x: picture.minX, y: picture.midY - initialsHeight / 2, w: side, h: initialsHeight)
        avatar.layer?.cornerRadius = side / 4
        let badge: CGFloat = detailed ? 14 : 12
        place(reason, x: picture.maxX - badge + 2, y: picture.maxY - badge + 2, w: badge, h: badge)
        let start = picture.maxX + 9
        if stacked {
            layoutStacked(start: start, end: edge, y: picture.minY)
        } else {
            let y = card.midY - height / 2
            let timeWidth = timestamp.intrinsicContentSize.width + stateLabel.intrinsicContentSize.width + 12
            let infoStart = edge - 3 * Self.actionWidth - timeWidth
            layoutAccessories(start: infoStart, end: edge, y: y, line: height)
            layoutDense(start: start, trailing: infoStart - 10, y: y, height: height)
        }
    }

    private var cardBounds: CGRect {
        CGRect(x: 0, y: 0, width: min(bounds.width, Self.readingWidth), height: bounds.height).insetBy(dx: WorkspaceCollectionMetrics.inset, dy: 3)
    }

    private func layoutAccessories(start: CGFloat, end: CGFloat, y: CGFloat, line: CGFloat) {
        let settledEnd = max(start, end - Self.actionWidth * 3)
        let timeWidth = min(settledEnd - start, timestamp.intrinsicContentSize.width + 4)
        place(timestamp, x: start, y: y, w: timeWidth, h: line)
        let statusStart = start + timeWidth + 6
        place(stateLabel, x: statusStart, y: y, w: settledEnd - statusStart, h: line)
        for (index, button) in [more, clear, mark].enumerated() {
            place(button, x: end - CGFloat(index + 1) * Self.actionWidth, y: y - 2, w: Self.actionWidth, h: max(Self.actionWidth, line))
        }
    }

    private func layoutStacked(start: CGFloat, end: CGFloat, y: CGFloat) {
        let width = max(1, end - start)
        let senderLine = Self.lineHeight(sender.font ?? style.font(15))
        let contextLine = Self.measure(context.stringValue, font: context.font ?? style.font(13), width: width)
        let previewHeight = Self.measurePreview(preview.stringValue, font: preview.font ?? style.font(15), width: width, density: density)
        context.isHidden = false
        context.preferredMaxLayoutWidth = width
        place(sender, x: start, y: y, w: width, h: senderLine)
        place(context, x: start, y: y + senderLine, w: width, h: contextLine)
        place(preview, x: start, y: y + senderLine + contextLine, w: width, h: previewHeight)
        layoutAccessories(start: start, end: end, y: y + senderLine + contextLine + previewHeight + 3,
                          line: Self.lineHeight(timestamp.font ?? style.font(12)))
    }

    private func layoutDense(start: CGFloat, trailing: CGFloat, y: CGFloat, height: CGFloat) {
        let space = max(0, trailing - start)
        let nameWidth = min(sender.intrinsicContentSize.width + 4, space * 0.42)
        let contextWidth = min((space - nameWidth) / 2, context.intrinsicContentSize.width + 4)
        context.preferredMaxLayoutWidth = contextWidth
        context.isHidden = false
        place(sender, x: start, y: y, w: nameWidth, h: height)
        place(context, x: start + nameWidth + 4, y: y, w: contextWidth, h: height)
        let previewStart = start + nameWidth + contextWidth + 12
        place(preview, x: previewStart, y: y, w: trailing - previewStart, h: height)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) + 2 }

    private func place(_ view: NSView, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        place(view, CGRect(x: x, y: y, width: max(0, w), height: h))
    }

    private func place(_ view: NSView, _ frame: CGRect) {
        if userInterfaceLayoutDirection == .rightToLeft {
            view.frame = CGRect(x: bounds.maxX - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        } else {
            view.frame = frame
        }
    }

    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let row else { return }
        if density == .detailed {
            let card = userInterfaceLayoutDirection == .rightToLeft
                ? cardBounds.offsetBy(dx: bounds.width - min(bounds.width, Self.readingWidth), dy: 0) : cardBounds
            let state = ActivityCard.state(hovered: hovered, selected: keyboardFocused, emphasized: keyboardFocused)
            let palette = Self.palette(style, fill: row.checked ? style.selection : style.surface)
            ActivityCard.draw(in: card, state: state, palette: palette)
            if row.opened && !keyboardFocused {
                style.accent.setStroke()
                NSBezierPath(roundedRect: card.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).stroke()
            }
        } else {
            let fill = row.checked ? style.selection : (hovered ? style.hover : style.surface)
            fill.setFill()
            bounds.fill()
            style.border.setFill()
            CGRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
            if row.opened || keyboardFocused {
                (keyboardFocused ? NSColor.keyboardFocusIndicatorColor : style.accent).setStroke()
                NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()
            }
        }
        if row.avatar == nil {
            style.hover.setFill()
            NSBezierPath(roundedRect: avatar.frame, xRadius: 5, yRadius: 5).fill()
        }
        guard row.unread > 0 else { return }
        let left: CGFloat = density == .detailed ? WorkspaceCollectionMetrics.inset + 1 : 0
        let leading = userInterfaceLayoutDirection == .rightToLeft ? bounds.width - left - 3 : left
        style.accent.setFill()
        NSBezierPath(roundedRect: CGRect(x: leading, y: 8, width: 3, height: bounds.height - 16), xRadius: 1.5, yRadius: 1.5).fill()
    }
}
