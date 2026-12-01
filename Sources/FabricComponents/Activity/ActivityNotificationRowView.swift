package import AppKit

/// A reusable notification cell. The table owns focus, scrolling and source activation.
package final class ActivityNotificationRowView: NSTableCellView {
    private let avatar = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private let reason = NSImageView()
    private let sender = NSTextField(labelWithString: "")
    private let context = NSTextField(labelWithString: "")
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
        timestamp.alignment = .right
        stateLabel.alignment = .right
        for view in [avatar, initials, reason, sender, context, preview, timestamp, stateLabel] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        for label in [sender, context, timestamp, stateLabel] {
            label.lineBreakMode = .byTruncatingTail
        }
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

    /// Measured pitch including the card gutter, with room for the configured font at every size.
    package static func height(for density: ActivityFeedDensity, scale: CGFloat) -> CGFloat {
        switch density {
        case .detailed: max(88, ceil(20 + 66 * scale))
        case .dense: max(40, ceil(12 + 22 * scale))
        }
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
        sender.font = style.font(density == .detailed ? 15 : 13, emphasized: unread)
        context.font = style.font(13)
        preview.font = style.font(14, emphasized: density == .dense && unread)
        preview.maximumNumberOfLines = density == .detailed ? 2 : 1
        preview.lineBreakMode = density == .detailed ? .byWordWrapping : .byTruncatingTail
        timestamp.font = style.font(12)
        stateLabel.font = style.font(12, emphasized: unread)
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
        timestamp.isHidden = actions
        stateLabel.isHidden = actions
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
        let card = bounds.insetBy(dx: detailed ? 12 : 0, dy: detailed ? 3 : 0)
        let inset = card.minX + (detailed ? 10 : 8)
        let edge = card.maxX - 10
        let side: CGFloat = detailed ? 36 : 24
        let picture = CGRect(x: inset + 22, y: detailed ? card.minY + 10 : card.midY - side / 2, width: side, height: side)
        place(checkbox, x: inset, y: picture.midY - 8, w: 16, h: 16)
        place(avatar, picture)
        let height = lineHeight(style.font(14))
        let initialsHeight = initials.font.map(lineHeight) ?? height
        place(initials, x: picture.minX, y: picture.midY - initialsHeight / 2, w: side, h: initialsHeight)
        avatar.layer?.cornerRadius = side / 4
        let badge: CGFloat = detailed ? 14 : 12
        place(reason, x: picture.maxX - badge + 2, y: picture.maxY - badge + 2, w: badge, h: badge)
        let trailing = layoutAccessories(edge: edge, y: picture.minY, line: height)
        let start = picture.maxX + 9
        if detailed {
            layoutDetailed(start: start, end: edge, trailing: trailing, y: picture.minY)
        } else {
            layoutDense(start: start, trailing: trailing, y: card.midY - height / 2, height: height)
        }
    }

    private func layoutAccessories(edge: CGFloat, y: CGFloat, line: CGFloat) -> CGFloat {
        let timeWidth = min(max(76, bounds.width * 0.35), timestamp.intrinsicContentSize.width + 4)
        let stateWidth = stateLabel.stringValue.isEmpty ? 0 : min(70, stateLabel.intrinsicContentSize.width + 6)
        let start = edge - max(72, timeWidth + stateWidth)
        place(timestamp, x: edge - timeWidth, y: y, w: timeWidth, h: line)
        place(stateLabel, x: edge - timeWidth - stateWidth, y: y, w: stateWidth, h: line)
        for (index, button) in [more, clear, mark].enumerated() {
            place(button, x: edge - CGFloat(index + 1) * 24, y: y - 3, w: 24, h: max(24, line + 3))
        }
        return start - 6
    }

    private func layoutDetailed(start: CGFloat, end: CGFloat, trailing: CGFloat, y: CGFloat) {
        let senderLine = lineHeight(style.font(15))
        let contextLine = lineHeight(style.font(13))
        context.isHidden = false
        place(sender, x: start, y: y, w: trailing - start, h: senderLine)
        place(context, x: start, y: y + senderLine, w: end - start, h: contextLine)
        place(preview, x: start, y: y + senderLine + contextLine, w: end - start, h: 2 * lineHeight(style.font(14)))
    }

    private func layoutDense(start: CGFloat, trailing: CGFloat, y: CGFloat, height: CGFloat) {
        let space = max(0, trailing - start)
        let nameWidth = min(sender.intrinsicContentSize.width + 4, space * 0.6)
        let contextRoom = space - nameWidth - 8
        let contextWidth = space >= 190 ? max(0, min(context.intrinsicContentSize.width + 5, contextRoom / 2)) : 0
        context.isHidden = contextWidth == 0
        place(sender, x: start, y: y, w: nameWidth, h: height)
        place(context, x: start + nameWidth + 4, y: y, w: contextWidth, h: height)
        let previewStart = start + nameWidth + (contextWidth == 0 ? 6 : contextWidth + 10)
        place(preview, x: previewStart, y: y, w: trailing - previewStart, h: height)
    }

    private func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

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
            let card = bounds.insetBy(dx: 12, dy: 3)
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
        let left: CGFloat = density == .detailed ? 13 : 0
        let leading = userInterfaceLayoutDirection == .rightToLeft ? bounds.width - left - 3 : left
        style.accent.setFill()
        NSBezierPath(roundedRect: CGRect(x: leading, y: 8, width: 3, height: bounds.height - 16), xRadius: 1.5, yRadius: 1.5).fill()
    }
}
