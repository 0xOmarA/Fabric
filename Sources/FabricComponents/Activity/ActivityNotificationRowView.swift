package import AppKit

/// A reusable notification row, as Slack's Activity row: full width over a 1 pt rule, the day's name above it when it
/// starts a new day. The table owns focus, scrolling and source activation; the feed owns the hovered row's buttons.
package final class ActivityNotificationRowView: NSTableCellView {
    private let avatar = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private let reason = NSImageView()
    private let unreadCount = NSTextField(labelWithString: "")
    private let sourceBadge = NSTextField(labelWithString: "")
    private let sender = NSTextField(labelWithString: "")
    private let senderID = NSTextField(labelWithString: "")
    private let context = NSTextField(labelWithString: "")
    private let subject = NSTextField(labelWithString: "")
    private let timestamp = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let checkbox = NotificationCheckbox(checkboxWithTitle: "", target: nil, action: nil)
    private var row: ActivityFeedRow?
    private var density: ActivityFeedDensity = .detailed
    private var isCleared = false
    private var isSelecting = false
    enum Hover { case none, passing, checkbox, actions }
    private var hover = Hover.none
    private var reservesActions = false
    private var keyboardFocused = false
    private var onAction: ((ActivityFeedAction) -> Void)?
    private var style: ActivityFeedStyle
    /// Hears the pointer enter and leave the row's content.
    var onHover: (CGPoint) -> Void = { _ in }
    var onLinkHover: (String, ActivityFeedLink?, NSView) -> Void = { _, _, _ in }
    var onLinkOpen: (String, ActivityFeedLink) -> Void = { _, _ in }
    private var links: [ActivityLinkView] = []

    /// A row in `style`; `installIconButton` is kept for hosts that build rows with buttons.
    package init(style: ActivityFeedStyle = .system, installIconButton: (IconButtonView) -> Void = { _ in }) {
        self.style = style
        super.init(frame: .zero)
        avatar.imageScaling = .scaleProportionallyUpOrDown
        avatar.wantsLayer = true
        avatar.layer?.masksToBounds = true
        reason.imageScaling = .scaleProportionallyDown
        initials.alignment = .center
        unreadCount.alignment = .center
        sourceBadge.alignment = .center
        senderID.lineBreakMode = .byTruncatingMiddle
        senderID.maximumNumberOfLines = 1
        for view in [avatar, initials, reason, sender, senderID, context, subject, timestamp, stateLabel, heading, unreadCount, sourceBadge] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        for label in [sender, context, timestamp, stateLabel, heading] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        checkbox.target = self
        checkbox.action = #selector(check)
        addSubview(checkbox)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    package required init?(coder: NSCoder) { nil }

    package override var isFlipped: Bool { true }

    /// Labels and artwork share the row's click target; the checkbox keeps its own.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSTextField || hit is NSImageView, subviews.contains(hit) { return self }
        return hit
    }

    // MARK: Metrics

    /// Padding, the name line and the divider in a detailed row.
    private static func nameBand(_ scale: CGFloat) -> CGFloat { 13.5 + 22.5 * max(1, scale) }
    /// The source under the name, or a status under the preview.
    private static func detailBand(_ scale: CGFloat) -> CGFloat { 8 + 16.25 * max(1, scale) }
    /// The space occupied by a reason glyph preceding the preview.
    private static let previewReasonWidth: CGFloat = 20
    /// A dense row: its padding round Slack's 29 pt line, and the rule.
    private static func denseHeight(_ scale: CGFloat) -> CGFloat { max(50, ceil(22.5 * scale + 20)) }
    /// The day heading's band over a detailed and a dense row.
    private static func headingHeight(_ density: ActivityFeedDensity) -> CGFloat { density == .detailed ? 50 : 42 }
    /// Every row lines up with the page checkbox, before and during selection.
    private static let selectionShift: CGFloat = 30
    private static let detailedTextX: CGFloat = 64
    /// Space for the widest compact count (99+) and its gap. Keep the buttons in
    /// the same columns when moving between one notification and a group.
    private static let groupedCountSpace: CGFloat = 44
    private static let statusGap: CGFloat = 16
    /// Reserve space in every detailed row so its preview never rewraps on hover.
    private static let actionsInset = RowActionsBarMetrics.box(buttons: 3, inRow: .zero).width + 16 + 8

    package static func height(for density: ActivityFeedDensity, scale: CGFloat) -> CGFloat {
        density == .detailed ? ceil(nameBand(scale) + 22.5 * scale + detailBand(scale) + 13) : denseHeight(scale)
    }

    /// One line at high zoom can otherwise leave just an ellipsis in every
    /// column. Both densities use the same header, with a shorter preview in Dense.
    private static func needsWideLines(_ width: CGFloat, scale: CGFloat) -> Bool {
        scale > 1.2 && width < 450 * scale
    }

    var usesWideLines: Bool { Self.needsWideLines(bounds.width, scale: style.scale) }

    private static func handleHeight(_ row: ActivityFeedRow?, scale: CGFloat) -> CGFloat {
        guard let id = row?.senderID, row?.sender != id else { return 0 }
        return ceil(16.25 * scale)
    }

    /// At regular text sizes a personal message can keep its source and status
    /// beside the sender. Leave the separate line for larger text and full IDs.
    private static func personalHeader(_ row: ActivityFeedRow, _ density: ActivityFeedDensity, _ scale: CGFloat) -> Bool {
        density == .detailed && row.isDirectMessage && row.senderID == nil && scale <= 1.2
    }

    /// Measures the words at the same width and font as they draw.
    static func height(
        for row: ActivityFeedRow, density: ActivityFeedDensity, style: ActivityFeedStyle, width: CGFloat,
        reservesActions: Bool = false, words: ActivityRowWords? = nil
    ) -> CGFloat {
        let top = row.heading == nil ? 0 : headingHeight(density)
        let wide = needsWideLines(width, scale: style.scale)
        guard density == .detailed || wide else {
            let stacked = stacksSender(width: width, scale: style.scale) ? ceil(45 * style.scale) + 11 : 0
            return top + max(denseHeight(style.scale), stacked)
        }
        let preview: CGFloat
        if density == .dense {
            preview = 22.5 * style.scale
        } else {
            let words = words ?? ActivityRowWords(row, style: style, density: .detailed)
            let reasonWidth = row.context.isEmpty && !row.preview.isEmpty && row.reason != nil ? previewReasonWidth : 0
            let end = reservesActions && !wide ? actionsInset : 20
            let textWidth = max(1, width - detailedTextX - end - reasonWidth - selectionShift)
            preview = words.height(width: textWidth)
        }
        if personalHeader(row, density, style.scale) {
            let previous = row.threadSubject == nil ? 0 : 22.5 * style.scale
            return top + nameBand(style.scale) + previous + preview + 13
        }
        let hasDetail = (density == .detailed && !row.context.isEmpty) || row.status?.isEmpty == false
        let handle = wide ? handleHeight(row, scale: style.scale) : 0
        return top + Self.nameBand(style.scale) + handle + preview + (hasDetail ? detailBand(style.scale) : 0) + 13
    }

    /// The row's content: everything under its day heading.
    package var contentFrame: CGRect {
        let top = row?.heading == nil ? 0 : Self.headingHeight(density)
        return CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }

    // MARK: Content

    /// Clears stale data whenever the table assigns the view to a different occurrence.
    func show(
        _ row: ActivityFeedRow, density: ActivityFeedDensity, style: ActivityFeedStyle, cleared: Bool,
        selecting: Bool, focused: Bool, hover: Hover = .none, reservesActions: Bool = false,
        measuredWords: ActivityRowWords? = nil, onAction: @escaping (ActivityFeedAction) -> Void
    ) {
        if self.row?.id != row.id || self.row?.pills != row.pills || self.row?.sender != row.sender {
            links.forEach { $0.disconnect() }
        }
        if density == .detailed, let measuredWords {
            // Keep the TextKit layout prepared at this row's actual width for drawing and link hit testing.
            words = measuredWords
        } else if self.row?.preview != row.preview || self.row?.pills != row.pills || self.row?.unread != row.unread || self.row?.searchMatch != row.searchMatch
            || self.row?.reactionEmphasis != row.reactionEmphasis || self.density != density || self.style.scale != style.scale {
            words = ActivityRowWords(row, style: style, density: density)
        } else {
            words?.applyColors(style, unread: row.unread > 0)
        }
        self.row = row
        self.density = density
        self.style = style
        self.hover = hover
        self.reservesActions = reservesActions
        isCleared = cleared
        isSelecting = selecting
        keyboardFocused = focused
        self.onAction = onAction
        applyText(row)
        applyActions(row)
        needsLayout = true
        needsDisplay = true
    }

    /// Updates the keyboard indicator without rebuilding the notification preview.
    func showKeyboardFocus(_ on: Bool) {
        guard on != keyboardFocused else { return }
        keyboardFocused = on
        updateSelectionControl()
        needsDisplay = true
    }

    /// On the way across the list only the row tint should follow the pointer.
    /// Someone heading straight for either control can use it immediately.
    func approach(at point: CGPoint) -> Hover {
        let leading = userInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - point.x : point.x
        if leading < 16 + Self.selectionShift { return .checkbox }
        let inset = density == .dense || usesWideLines ? denseActionInset : 16
        return leading >= bounds.width - inset - actionWidth - 8 ? .actions : .passing
    }

    func showHover(_ next: Hover) {
        guard next != hover else { return }
        hover = next
        updateSelectionControl()
        if density == .dense || usesWideLines { showDenseActions() }
        needsDisplay = true
    }

    private func applyText(_ row: ActivityFeedRow) {
        let unread = row.unread > 0
        let ink = unread ? style.unreadText : style.rowText
        sender.stringValue = row.sender
        sender.lineBreakMode = row.sender == row.senderID ? .byTruncatingMiddle : .byTruncatingTail
        sender.toolTip = row.senderID
        senderID.isHidden = row.senderID == nil || row.senderID == row.sender
        senderID.stringValue = row.senderID ?? ""
        senderID.toolTip = row.senderID
        senderID.font = style.font(13)
        senderID.textColor = style.rowMeta
        let nameFont = style.font(15, emphasized: unread || density == .detailed)
        let name = unread && density == .detailed ? (style.senderFont ?? nameFont) : nameFont
        // IDs without a display name have to share a line with the clock. Keep
        // them legible at large sizes without losing the distinguishing characters.
        sender.font = row.sender == row.senderID ? style.controlFont(min(18, name.pointSize), emphasized: unread) : name
        unreadCount.isHidden = row.unread <= 1
        unreadCount.stringValue = row.unread > 99 ? "99+" : row.unread.formatted(.number.grouping(.never))
        unreadCount.font = style.controlFont(10, emphasized: true)
        unreadCount.textColor = style.badgeText
        unreadCount.toolTip = unread ? row.unread.formatted() : nil
        sourceBadge.stringValue = row.sourceBadge ?? ""
        sourceBadge.font = style.controlFont(10, emphasized: true)
        sourceBadge.textColor = style.rowMeta
        sender.textColor = ink
        timestamp.isHidden = false
        timestamp.stringValue = row.time
        timestamp.toolTip = row.absoluteTime
        timestamp.font = style.controlFont(min(20, 13 * style.scale))
        timestamp.textColor = style.rowMeta
        let personal = Self.personalHeader(row, density, style.scale)
        context.stringValue = if personal {
            row.threadSubject ?? ""
        } else if density == .dense, row.isDirectMessage {
            // The DM glyph in All or the DMs tab itself already names the source.
            ""
        } else if density == .detailed, let subject = row.threadSubject {
            row.context + "  ·  " + subject
        } else { row.context }
        if context.toolTip != row.threadSubject { context.toolTip = row.threadSubject }
        subject.stringValue = density == .dense ? row.threadSubject.map { "·   " + $0 } ?? "" : ""
        subject.font = style.font(13)
        subject.textColor = style.rowMeta
        let meta = style.font(13, emphasized: density == .dense && unread)
        context.font = personal ? style.font(15) : meta
        context.textColor = personal ? ink : style.rowMeta
        if personal, row.reason == nil {
            stateLabel.stringValue = row.status.map { "·  " + $0 } ?? ""
        } else {
            stateLabel.stringValue = row.status ?? (personal ? row.context : "")
        }
        stateLabel.font = meta
        stateLabel.textColor = style.rowMeta
        heading.stringValue = row.heading ?? ""
        heading.font = style.controlFont(13, emphasized: true)
        heading.textColor = style.rowText
        avatar.image = row.avatar
        initials.stringValue = initialsOf(row.sender)
        initials.font = style.controlFont(density == .detailed ? 12 : 9, emphasized: true)
        initials.textColor = style.ink
        initials.isHidden = row.avatar != nil
        reason.image = row.reason
        reason.contentTintColor = style.rowMeta
        setAccessibilityLabel(row.spokenLabel)
        setAccessibilityIdentifier("activity-row-\(row.id)")
    }

    /// Detailed is for reading. Show the individual choice on approach
    /// and the entire column once someone starts selecting. Never move the
    /// portraits or remove a control from the keyboard or accessibility tree.
    private func updateSelectionControl() {
        checkbox.showsOutline = density == .dense || isSelecting || hover == .checkbox || hover == .actions || keyboardFocused
    }

    private func applyActions(_ row: ActivityFeedRow) {
        updateSelectionControl()
        checkbox.state = row.checked ? .on : .off
        checkbox.style = style
        let selectionAction = row.checked ? "Deselect notification" : "Select notification"
        checkbox.setAccessibilityIdentifier("activity-select-\(row.id)")
        let name = [selectionAction, row.spokenSender, row.context.isEmpty ? row.preview : row.context, row.absoluteTime ?? row.time]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        checkbox.setAccessibilityLabel(name)
        checkbox.cell?.setAccessibilityLabel(name)
        let markTitle = row.unread > 0 ? "Mark as Read" : "Mark as Unread"
        let clearTitle = isCleared ? "Restore" : "Clear"
        var actions = [
            NSAccessibilityCustomAction(name: selectionAction) { [weak self] in self?.check(); return self != nil },
        ]
        if showsMark {
            actions.append(NSAccessibilityCustomAction(name: markTitle) { [weak self] in self?.markRow(); return self != nil })
        }
        actions.append(contentsOf: [
            NSAccessibilityCustomAction(name: clearTitle) { [weak self] in self?.clearRow(); return self != nil },
            NSAccessibilityCustomAction(name: "More actions") { [weak self] in self?.moreActions(); return self != nil },
        ])
        setAccessibilityCustomActions(actions)
    }

    private func initialsOf(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    package override func mouseEntered(with event: NSEvent) {
        onHover(event.locationInWindow)
    }

    package override func mouseExited(with event: NSEvent) {
        onHover(event.locationInWindow)
    }

    @objc private func check() {
        if let row { onAction?(.check(row.id, range: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)) }
    }

    private func markRow() {
        if let row { onAction?(.mark(row.id, unread: row.unread == 0)) }
    }

    private func clearRow() {
        if let row { onAction?(.clear(row.id)) }
    }

    private func moreActions() {
        if let row { onAction?(.more(row.id)) }
    }

    package override func accessibilityPerformPress() -> Bool {
        guard let row else { return false }
        onAction?(.open(row.id))
        return true
    }

    // MARK: Layout

    private var words: ActivityRowWords?

    /// Where the words draw.
    private var wordsFrame: CGRect = .zero

    package override func layout() {
        super.layout()
        let content = contentFrame
        let headingTop: CGFloat = density == .detailed ? 16 : 12
        heading.isHidden = row?.heading == nil
        place(heading, x: 16, lineTop: headingTop, line: 18, width: bounds.width - 36)
        if density == .detailed || usesWideLines {
            layoutDetailed(content)
        } else {
            layoutDense(content)
        }
        place(checkbox, CGRect(x: 17, y: avatar.frame.midY - 14, width: 28, height: 28))
        // Only the unused end of a complete line can take a thread subject.
        // A cut-off quote makes the reply itself look incomplete.
        var fits = false
        if !subject.stringValue.isEmpty, let used = words?.completeLine(at: wordsFrame.width) {
            let width = ceil(subject.attributedStringValue.size().width)
            // The message's writing direction is independent of the window's.
            let offset = used.minX < 1 ? ceil(used.maxX) + 11 : floor(used.minX) - width - 11
            if offset >= 0, offset + width <= wordsFrame.width {
                let x = userInterfaceLayoutDirection == .rightToLeft ? wordsFrame.maxX - offset - width : wordsFrame.minX + offset
                place(subject, x: x, lineTop: wordsFrame.minY, line: wordsFrame.height, width: width)
                fits = true
            }
        }
        subject.isHidden = !fits
        layoutLinks()
    }

    private func layoutLinks() {
        guard let row else { return }
        var parts: [(ActivityFeedLink, CGRect, String?, SenderHitTargetView.Part)] = []
        if row.hasSenderLink, let font = sender.font {
            parts.append((.sender, avatar.frame, nil, .picture))
            let frame = sender.frame.insetBy(dx: 2, dy: 0)
            if frame.width > 0 {
                parts.append((.sender, frame, row.spokenSender, .name(font: font, colour: sender.textColor ?? style.rowText)))
            }
        }
        for (index, frame, text, font, ink) in words?.links(in: wordsFrame) ?? [] {
            parts.append((.pill(index), frame, text, .name(font: font, colour: ink)))
        }
        while links.count > parts.count {
            let link = links.removeLast()
            link.disconnect()
            link.removeFromSuperview()
        }
        for (index, part) in parts.enumerated() {
            if index == links.count {
                let view = ActivityLinkView(frame: .zero)
                links.append(view)
                addSubview(view)
            }
            links[index].show(part.0, row: row.id, frame: part.1, label: part.2, part: part.3,
                              hover: onLinkHover, open: onLinkOpen)
        }
    }

    /// Keep the counter aligned to the first line, even when a preview wraps.
    var badgeSpace: CGFloat {
        unreadCount.isHidden ? 0 : max(20, ceil(unreadCount.attributedStringValue.size().width) + 16) + 8
    }

    private func layoutCount(centerY: CGFloat, after clock: CGFloat? = nil) {
        guard !unreadCount.isHidden else { return }
        let height = ceil(unreadCount.intrinsicContentSize.height)
        let x = clock.map { $0 + 8 } ?? (bounds.width - 12 - badgeSpace)
        place(unreadCount, CGRect(x: x, y: centerY - height / 2,
                                  width: badgeSpace - 8, height: height))
    }

    private func layoutDetailed(_ content: CGRect) {
        let top = content.minY
        let side: CGFloat = 36
        place(avatar, CGRect(x: 16 + Self.selectionShift, y: top + 14, width: side, height: side))
        avatar.layer?.cornerRadius = side * 2 / 9
        placeInitials(in: avatar.frame)
        let x = Self.detailedTextX + Self.selectionShift
        let wide = usesWideLines
        let end = bounds.width - (reservesActions && !wide ? Self.actionsInset : 20)
        let handle = wide ? Self.handleHeight(row, scale: style.scale) : 0
        unreadCount.isHidden = (row?.unread ?? 0) <= 1
        if !wide { timestamp.isHidden = false }
        let timeWidth = ceil(timestamp.attributedStringValue.size().width)
        let middle = top + 13.75 + 11.25 * style.scale
        let personal = row.map { Self.personalHeader($0, density, style.scale) } == true
        let originSpace: CGFloat = personal && reason.image != nil ? 28 : 0
        let headerEnd = end - (wide ? countColumn : badgeSpace) - originSpace
        let actionRoom = sharesCountSpace ? actionWidth - badgeSpace : actionWidth
        let reserved = wide ? max(timeWidth, actionRoom) + 8 : min(80, timeWidth + 8)
        let timeX = layoutSender(x: x, top: top + 13.75, width: max(0, headerEnd - x - reserved))
        let clockX = wide ? max(x, headerEnd - timeWidth) : timeX + 8
        let clockWidth = min(timeWidth, max(0, headerEnd - clockX))
        place(timestamp, x: clockX, lineTop: middle - 8.125 * style.scale, line: 16.25 * style.scale, width: clockWidth)
        layoutCount(centerY: middle, after: clockX + clockWidth)
        if wide { showDenseActions() }
        if handle > 0 {
            place(senderID, x: x, lineTop: top + Self.nameBand(style.scale), line: handle, width: max(0, end - x))
        }
        let hasContext = density == .detailed && !context.stringValue.isEmpty
        let reasonBesidePreview = !personal && reason.image != nil && !hasContext && row?.preview.isEmpty == false
        let previewX = x + (reasonBesidePreview ? Self.previewReasonWidth : 0)
        let textWidth = max(1, end - previewX)
        let wordsHeight = words?.height(width: textWidth) ?? 22.5 * style.scale
        let afterName = top + Self.nameBand(style.scale) + handle
        let detail = personal ? 22.5 * style.scale : Self.detailBand(style.scale)
        let previewY = afterName + (hasContext ? detail : 0)
        wordsFrame = CGRect(x: previewX, y: previewY, width: textWidth, height: wordsHeight)
        context.isHidden = !hasContext
        if personal {
            let source = clockX + clockWidth + badgeSpace + 8
            reason.isHidden = originSpace == 0
            place(reason, CGRect(x: source, y: middle - 8, width: 16, height: 16))
            let labelX = source + (originSpace > 0 ? 20 : 0)
            let width = ceil(stateLabel.attributedStringValue.size().width)
            stateLabel.isHidden = width == 0 || labelX + width > end
            place(stateLabel, x: labelX, lineTop: middle - 8.125 * style.scale, line: 16.25 * style.scale, width: width)
            place(context, x: previewX, lineTop: afterName, line: detail, width: textWidth)
            return
        }
        let detailY = hasContext ? afterName : wordsFrame.maxY + 8
        let reasonBesideContext = reason.image != nil && hasContext
        let reasonY = reasonBesidePreview ? wordsFrame.minY + (22.5 * style.scale - 16) / 2 : detailY + 8.125 * style.scale - 8
        place(reason, CGRect(x: x, y: reasonY, width: 16, height: 16))
        reason.isHidden = !reasonBesidePreview && !reasonBesideContext
        let contextX = x + (reasonBesideContext ? 20 : 0)
        let statusRoom = stateLabel.stringValue.isEmpty ? 0 : ceil(stateLabel.attributedStringValue.size().width) + Self.statusGap
        let reserve = row?.threadSubject != nil && end - contextX - statusRoom >= 140 * style.scale ? statusRoom : 0
        let contextWidth = min(ceil(context.attributedStringValue.size().width), max(0, end - contextX - reserve))
        place(context, x: contextX, lineTop: detailY, line: 16.25 * style.scale, width: contextWidth)
        let stateX = hasContext ? contextX + contextWidth + Self.statusGap : previewX
        place(stateLabel, x: stateX, lineTop: detailY, line: 16.25 * style.scale, width: max(0, end - stateX))
        // A clipped “Replied to an earlier message” would make the latest
        // question look answered. Keep the full status in the spoken row.
        stateLabel.isHidden = stateLabel.stringValue.isEmpty || (hasContext && stateLabel.attributedStringValue.size().width > end - stateX)
    }

    var showsMark: Bool {
        guard let row else { return false }
        return !isCleared && (row.unread > 0 || row.allowsMarkUnread)
    }

    var actionWidth: CGFloat {
        RowActionsBarMetrics.box(buttons: showsMark ? 3 : 2, inRow: bounds).width
    }

    /// With the name above the preview, the unread count fits beside the name.
    /// Keep the trailing controls aligned even between single and grouped messages.
    private var stackedSender: Bool {
        density == .dense && !usesWideLines && Self.stacksSender(width: bounds.width, scale: style.scale)
    }
    private var sharesCountSpace: Bool { !stackedSender && bounds.width < 560 }
    private var countColumn: CGFloat { sharesCountSpace ? badgeSpace : Self.groupedCountSpace }
    var denseActionInset: CGFloat { 20 + (stackedSender || sharesCountSpace ? 0 : Self.groupedCountSpace) }

    /// Swaps the timestamp for actions while preserving the width of the preview.
    private func showDenseActions() {
        let showing = hover == .actions && !isSelecting && row?.checked != true
        timestamp.isHidden = showing
        unreadCount.isHidden = (row?.unread ?? 0) <= 1 || (showing && sharesCountSpace)
    }

    /// A split pane puts the sender and source above the preview.
    private static func stacksSender(width: CGFloat, scale: CGFloat) -> Bool {
        width < 880 * scale
    }

    private func layoutDense(_ content: CGRect) {
        let middle = content.midY - 0.5
        let stacked = stackedSender
        let side: CGFloat = stacked ? 28 : 20
        place(avatar, CGRect(x: 16 + Self.selectionShift, y: middle - side / 2, width: side, height: side))
        avatar.layer?.cornerRadius = max(4, side * 2 / 9)
        placeInitials(in: avatar.frame)
        let line = 22.5 * style.scale
        let small = 16.25 * style.scale
        let width = bounds.width - Self.selectionShift
        let timeWidth = min(width * 0.22, ceil(timestamp.attributedStringValue.size().width))
        unreadCount.isHidden = (row?.unread ?? 0) <= 1
        let firstLine = middle - (stacked ? line / 2 : 0)
        let secondLine = middle + (stacked ? line / 2 : 0)
        let timeX = bounds.width - 20 - (stacked ? 0 : countColumn) - timeWidth
        if !stacked { layoutCount(centerY: middle) }
        showDenseActions()
        place(timestamp, x: timeX, lineTop: firstLine - small / 2, line: small, width: timeWidth)
        let senderX = avatar.frame.width + 24 + Self.selectionShift
        // Hover only exchanges controls for metadata. Never reflow the preview or hide a
        // channel name as the person moves down the list.
        let actionX = bounds.width - denseActionInset - actionWidth
        let trailing = min(timeX, actionX) - 12
        let column = row?.senderID == nil ? min(144, floor(width * 0.22)) : min(266 * style.scale, floor(width * 0.38))
        let previewStart = stacked ? senderX : senderX + column + 8
        reason.isHidden = reason.image == nil
        let reasonWidth: CGFloat = reason.isHidden ? 0 : 24
        // Reserve at least half a line for the sender in a split, or the message
        // in the single-line layout. Hover never changes either text column.
        let half = max(0, floor((trailing - previewStart - reasonWidth - 16) / 2))
        let showsContext = !context.stringValue.isEmpty && half >= 8 * (context.font?.pointSize ?? 13)
        context.isHidden = !showsContext
        let contextWidth = min(ceil(context.attributedStringValue.size().width), half)
        let statusWidth = ceil(stateLabel.attributedStringValue.size().width)
        let required = context.stringValue.isEmpty ? statusWidth : contextWidth + statusWidth + Self.statusGap
        // A partial reply status can give the wrong impression about which message was answered.
        let showsStatus = !stateLabel.stringValue.isEmpty && required <= half && (context.stringValue.isEmpty || showsContext)
        stateLabel.isHidden = !showsStatus
        let contextEnd = showsStatus ? trailing - statusWidth - Self.statusGap : trailing
        let contextX = contextEnd - contextWidth
        place(context, x: contextX, lineTop: firstLine - small / 2, line: small, width: contextWidth)
        if showsStatus {
            place(stateLabel, x: trailing - statusWidth, lineTop: firstLine - small / 2, line: small, width: statusWidth)
        }
        let besideSource = stacked && showsContext
        let reasonX = besideSource ? contextX - reasonWidth : previewStart
        place(reason, CGRect(x: reasonX, y: (besideSource ? firstLine : secondLine) - 10, width: 20, height: 20))
        let textEnd = showsContext ? (besideSource ? reasonX : contextX) - 16 : contextEnd
        let nameEnd = layoutSender(x: senderX, top: firstLine - line / 2, width: stacked ? max(0, textEnd - senderX - badgeSpace) : column)
        if stacked { layoutCount(centerY: firstLine, after: nameEnd) }
        let x = previewStart + (besideSource ? 0 : reasonWidth)
        wordsFrame = CGRect(x: x, y: secondLine - line / 2, width: max(1, (stacked ? trailing : textEnd) - x), height: line)
    }

    /// Fits an optional source label alongside the sender without taking space from the timestamp.
    private func layoutSender(x: CGFloat, top: CGFloat, width: CGFloat) -> CGFloat {
        let line = 22.5 * style.scale
        if let full = row?.senderID, let short = row?.shortSenderID, !senderID.isHidden, let font = senderID.font {
            let fits = sender.attributedStringValue.size().width + 8 + (full as NSString).size(withAttributes: [.font: font]).width <= width
            let display = usesWideLines || fits ? full : short
            if senderID.stringValue != display { senderID.stringValue = display }
        }
        if !senderID.isHidden && !usesWideLines {
            sourceBadge.isHidden = true
            let idWidth = min(ceil(senderID.attributedStringValue.size().width), width)
            let available = max(0, width - idWidth - 7)
            let nameWidth = available < 32 ? 0 : min(ceil(sender.attributedStringValue.size().width), available)
            sender.isHidden = nameWidth == 0
            place(sender, x: x, lineTop: top, line: line, width: nameWidth)
            let start = nameWidth > 0 ? x + nameWidth + 7 : x
            place(senderID, x: start, lineTop: top, line: line, width: idWidth)
            return start + idWidth
        }
        sender.isHidden = false
        let badgeWidth = ceil(sourceBadge.intrinsicContentSize.width) + 6
        let hasBadge = !sourceBadge.stringValue.isEmpty && width >= badgeWidth + 28
        let reserved = hasBadge ? badgeWidth + 5 : 0
        let nameWidth = min(ceil(sender.attributedStringValue.size().width), max(0, width - reserved))
        place(sender, x: x, lineTop: top, line: line, width: nameWidth)
        sourceBadge.isHidden = !hasBadge
        if hasBadge {
            place(sourceBadge, x: x + nameWidth + 5, lineTop: top, line: line, width: badgeWidth - 4)
        }
        return x + nameWidth + reserved
    }

    private func placeInitials(in picture: CGRect) {
        let height = ceil(initials.intrinsicContentSize.height)
        place(initials, CGRect(x: picture.minX, y: picture.midY - height / 2, width: picture.width, height: height))
    }

    /// A label's frame with its words at `x` on a line of `line` points whose top is `lineTop`.
    private func place(_ label: NSTextField, x: CGFloat, lineTop: CGFloat, line: CGFloat, width: CGFloat) {
        let height = ceil(label.intrinsicContentSize.height)
        let y = ((lineTop + (line - height) / 2) * 2).rounded() / 2
        place(label, CGRect(x: x - 2, y: y, width: max(0, width) + 4, height: height))
    }

    private func place(_ view: NSView, _ frame: CGRect) {
        if userInterfaceLayoutDirection == .rightToLeft {
            view.frame = CGRect(x: bounds.maxX - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        } else {
            view.frame = frame
        }
    }

    // MARK: Drawing

    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let row else { return }
        let content = contentFrame
        let fill: NSColor? = row.checked ? style.bulkSelection : row.opened ? style.selection : hover != .none ? style.hover : nil
        if let fill {
            fill.setFill()
            content.fill(using: .sourceOver)
        }
        style.border.setFill()
        CGRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
        if !context.isHidden && !stateLabel.isHidden && !Self.personalHeader(row, density, style.scale) {
            let x = (min(context.frame.maxX, stateLabel.frame.maxX) + max(context.frame.minX, stateLabel.frame.minX)) / 2
            style.rowMeta.setFill()
            NSBezierPath(ovalIn: CGRect(x: x - 1, y: context.frame.midY - 1, width: 2, height: 2)).fill()
        }
        if row.unread > 0 {
            // A single unread is a state. Keep its mark next to the sender in either
            // reading direction, reserving numbers for groups with more to catch up on.
            let x = userInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - 3 : 0
            let mark = CGRect(x: x, y: content.minY + 5, width: 3, height: max(0, content.height - 10))
            (style.tabUnderline ?? style.accent).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 1.5, yRadius: 1.5).fill()
        }
        if keyboardFocused {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: content.insetBy(dx: 3.5, dy: 2.5), xRadius: 4, yRadius: 4)
            ring.lineWidth = 1
            ring.stroke()
        }
        if !unreadCount.isHidden {
            style.badgeFill.setFill()
            let frame = unreadCount.frame.insetBy(dx: 0, dy: (unreadCount.frame.height - 20) / 2)
            NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
        }
        if !sourceBadge.isHidden {
            style.hover.setFill()
            NSBezierPath(roundedRect: sourceBadge.frame, xRadius: 3, yRadius: 3).fill()
        }
        if row.avatar == nil, !avatar.frame.isEmpty {
            style.toggleTrack.withAlphaComponent(avatar.alphaValue * style.toggleTrack.alphaComponent).setFill()
            NSBezierPath(roundedRect: avatar.frame, xRadius: avatar.layer?.cornerRadius ?? 4, yRadius: avatar.layer?.cornerRadius ?? 4).fill()
        }
        var frame = wordsFrame
        if userInterfaceLayoutDirection == .rightToLeft { frame.origin.x = bounds.width - frame.maxX }
        words?.draw(in: frame)
    }
}

/// A row's words as Slack sets them: 15 pt on 22.5 pt lines, a mention or room name on a rounded tint in the link colour.
final class ActivityRowWords {
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private let body: NSFont
    private let line: CGFloat
    private var pills: [ActivityFeedPill]
    private var fullPreview: (text: NSAttributedString, pills: [ActivityFeedPill])?
    private let focus: NSRange?
    private var pillFill: NSColor
    private var ownMentionFill: NSColor
    private var ink: NSColor
    private var linkInk: NSColor
    private var ownInk: NSColor
    private var measuredHeight: CGFloat?
    private var widestWrapped: CGFloat = 0
    private var narrowestSingleLine: CGFloat = .infinity
    private var checkedWrapBoundary = false

    convenience init(_ row: ActivityFeedRow, style: ActivityFeedStyle, density: ActivityFeedDensity) {
        let preview = density == .dense ? row.invitationRoom ?? row.preview : row.preview
        self.init(preview, pills: row.pills, style: style, unread: row.unread > 0, lines: density == .detailed ? 2 : 1,
                  emphasis: density == .detailed ? row.reactionEmphasis : [], match: preview == row.preview ? row.searchMatch : nil)
    }

    init(_ text: String, pills found: [ActivityFeedPill], style: ActivityFeedStyle, unread: Bool, lines: Int,
         emphasis: [NSRange] = [], match: NSRange? = nil) {
        line = 22.5 * style.scale
        pillFill = style.pillFill
        ownMentionFill = style.ownMentionFill
        ink = unread ? style.unreadText : style.rowText
        linkInk = style.link
        ownInk = style.ownMentionText
        body = style.font(15)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        paragraph.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        let flat = lines == 1 ? text.components(separatedBy: .newlines).joined(separator: " ") : text
        let string = NSMutableAttributedString(string: flat, attributes: [
            .font: body, .foregroundColor: unread ? style.unreadText : style.rowText, .paragraphStyle: paragraph,
            .baselineOffset: (line - (body.ascender - body.descender)) / 2,
        ])
        var pills: [ActivityFeedPill] = []
        let ns = flat as NSString
        for range in emphasis + (match.map { [$0] } ?? []) where range.length > 0 && NSMaxRange(range) <= ns.length {
            string.addAttribute(.font, value: style.font(15, emphasized: true), range: range)
        }
        // Joining lines can move the words, so the pills only stand where the text kept its length.
        for pill in ns.length == (text as NSString).length ? found : [] {
            let range = pill.range
            guard range.length > 0, NSMaxRange(range) <= ns.length else { continue }
            // Keep short display names together without changing their UTF-16 ranges.
            if range.length < 60 {
                let name = ns.substring(with: range)
                if name.contains(" ") {
                    string.mutableString.replaceCharacters(in: range, with: name.replacingOccurrences(of: " ", with: "\u{00a0}"))
                }
            }
            string.addAttribute(.foregroundColor, value: pill.isOwnMention ? style.ownMentionText : style.link, range: range)
            if ns.character(at: range.location) == 35 {
                string.addAttribute(.font, value: style.font(15, emphasized: true), range: range)
            }
            string.addAttribute(.kern, value: 2, range: NSRange(location: range.location + range.length - 1, length: 1))
            if range.location > 0 {
                string.addAttribute(.kern, value: 2, range: NSRange(location: range.location - 1, length: 1))
            }
            pills.append(pill)
        }
        if pills.first?.range.location == 0 {
            paragraph.firstLineHeadIndent = 2
            string.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: string.length))
        }
        self.pills = pills
        if let match, match.length > 0, NSMaxRange(match) <= ns.length {
            focus = pills.first(where: { NSIntersectionRange($0.range, match).length > 0 })?.range ?? match
        } else {
            focus = pills.first(where: \.isOwnMention)?.range
        }
        storage = NSTextStorage(attributedString: string)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = lines
        container.lineBreakMode = .byTruncatingTail
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    func applyColors(_ style: ActivityFeedStyle, unread: Bool) {
        let bodyInk = unread ? style.unreadText : style.rowText
        pillFill = style.pillFill
        ownMentionFill = style.ownMentionFill
        guard ink != bodyInk || linkInk != style.link || ownInk != style.ownMentionText else { return }
        restoreFullPreview()
        ink = bodyInk
        linkInk = style.link
        ownInk = style.ownMentionText
        storage.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: storage.length))
        for pill in pills {
            storage.addAttribute(.foregroundColor, value: pill.isOwnMention ? ownInk : linkInk, range: pill.range)
        }
    }

    /// Only visible glyphs are clickable, including individual fragments of a wrapped pill.
    func links(in rect: CGRect) -> [(Int, CGRect, String, NSFont, NSColor)] {
        guard rect.width > 0, !pills.isEmpty else { return [] }
        layout(width: rect.width)
        let visible = manager.glyphRange(for: container)
        var links: [(Int, CGRect, String, NSFont, NSColor)] = []
        for pill in pills {
            guard let index = pill.linkIndex else { continue }
            let glyphs = unsafe manager.glyphRange(forCharacterRange: pill.range, actualCharacterRange: nil)
            let shown = NSIntersectionRange(glyphs, visible)
            guard shown.length > 0 else { continue }
            let text = (storage.string as NSString).substring(with: pill.range).replacingOccurrences(of: "\u{00a0}", with: " ")
            let font = unsafe storage.attribute(.font, at: pill.range.location, effectiveRange: nil) as? NSFont ?? body
            unsafe manager.enumerateLineFragments(forGlyphRange: shown) { line, _, _, lineGlyphs, _ in
                let drawn = self.inkRange(NSIntersectionRange(shown, lineGlyphs))
                guard drawn.length > 0 else { return }
                let width = self.manager.boundingRect(forGlyphRange: drawn, in: self.container)
                let baseline = line.minY + self.manager.location(forGlyphAt: drawn.location).y
                let frame = CGRect(x: rect.minX + width.minX, y: rect.minY + baseline - font.ascender,
                                   width: width.width, height: font.ascender - font.descender)
                guard frame.width > 0 else { return }
                links.append((index, frame, text, font, pill.isOwnMention ? self.ownInk : self.linkInk))
            }
        }
        return links
    }

    private func layout(width: CGFloat) {
        if container.size.width != width {
            restoreFullPreview()
            container.size.width = width
            measuredHeight = nil
            if let focus {
                manager.ensureLayout(for: container)
                showContext(around: focus)
            }
        }
        manager.ensureLayout(for: container)
    }

    /// TextKit includes the characters it replaced with an ellipsis in its
    /// glyph range. A hidden name should neither tint it nor take a click.
    private func inkRange(_ fragment: NSRange) -> NSRange {
        guard fragment.length > 0 else { return fragment }
        let omitted = manager.truncatedGlyphRange(inLineFragmentForGlyphAt: fragment.location)
        guard omitted.location != NSNotFound else { return fragment }
        return NSRange(location: fragment.location, length: max(0, min(fragment.length, omitted.location - fragment.location)))
    }

    private func restoreFullPreview() {
        guard let fullPreview else { return }
        storage.setAttributedString(fullPreview.text)
        pills = fullPreview.pills
        self.fullPreview = nil
        container.size.width = 0
        measuredHeight = nil
    }

    /// Keep the opening line in the detailed feed and use the last line for
    /// the actual mention if it would otherwise be cut off. Never turn a
    /// partial link into a new target when the pane narrows.
    private func showContext(around range: NSRange) {
        let shown = manager.glyphRange(for: container)
        guard shown.length > 0, range.location > 0 else { return }
        let target = unsafe manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard inkRange(NSIntersectionRange(target, shown)).length < target.length else { return }
        let text = storage.string as NSString
        let before = text.substring(to: range.location)
        // Work back from the name to the beginning of its sentence. Reserve
        // room for the ellipsis and punctuation as well as the whole name.
        let name = text.substring(with: range)
        let font: [NSAttributedString.Key: Any] = [.font: body]
        var left = container.size.width - (("… " + name + "?") as NSString).size(withAttributes: font).width - 8
        var start = range.location
        for word in before.split(whereSeparator: \.isWhitespace).reversed() {
            if word == "·" || word == "•" || word == "…" { break }
            if start < range.location, let last = word.last, ".!。！".contains(last) { break }
            left -= ((String(word) + " ") as NSString).size(withAttributes: font).width
            guard left >= 0 else { break }
            start = before[..<word.startIndex].utf16.count
        }
        var end = 0
        if container.maximumNumberOfLines > 1 {
            var first = NSRange()
            _ = unsafe manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: &first)
            let line = unsafe manager.characterRange(forGlyphRange: first, actualGlyphRange: nil)
            end = min(NSMaxRange(line), start)
            let opening = text.substring(to: end)
            if let stop = opening.lastIndex(where: { ".!。！?？؟".contains($0) }) {
                end = opening[...stop].utf16.count
            }
            if let link = pills.first(where: { NSLocationInRange(end, $0.range) }) { end = link.range.location }
        }
        guard end < start else { return }
        let cut = NSRange(location: end, length: start - end)
        let replacement = end > 0 ? "\n… " : "… "
        let delta = replacement.utf16.count - cut.length
        fullPreview = (NSAttributedString(attributedString: storage), pills)
        pills = pills.compactMap { pill in
            if NSMaxRange(pill.range) <= end { return pill }
            guard pill.range.location >= start else { return nil }
            return ActivityFeedPill(range: NSRange(location: pill.range.location + delta, length: pill.range.length),
                                    isOwnMention: pill.isOwnMention, linkIndex: pill.linkIndex)
        }
        var attributes = unsafe storage.attributes(at: 0, effectiveRange: nil)
        attributes[.foregroundColor] = ink
        attributes[.font] = body
        attributes[.kern] = nil
        storage.replaceCharacters(in: cut, with: NSAttributedString(string: replacement, attributes: attributes))
    }

    /// The words' height `width` wide: whole lines.
    func height(width: CGFloat) -> CGFloat {
        guard storage.length > 0, container.maximumNumberOfLines > 1 else { return line }
        // At usable widths, a two-line preview stays on two lines as the pane narrows. Keep the measured bounds
        // so resizing doesn't ask TextKit to lay out every offscreen preview again.
        if width >= narrowestSingleLine { return line }
        if width >= 64, width <= widestWrapped { return 2 * line }
        // A stationary feed needs one measurement, at its actual width. Probe the wrap
        // boundary only when a subsequent resize asks for a width we can't already answer.
        let resizing = narrowestSingleLine.isFinite || widestWrapped > 0
        let height = measuredHeight(at: width)
        rememberHeight(height, at: width)
        if resizing && !checkedWrapBoundary {
            checkedWrapBoundary = true
            // Find the neighbourhood of the wrap point from the actual glyphs, then verify the height on each side
            // with TextKit. This also accounts for mentions, paragraph indents and explicit line breaks.
            let wide = height == line ? width : max(width, 2048)
            let wideHeight = measuredHeight(at: wide)
            if wideHeight == line {
                let edge = min(wide, max(64, ceil(manager.usedRect(for: container).maxX) + 1))
                rememberHeight(measuredHeight(at: edge), at: edge)
                let narrower = edge - 2
                rememberHeight(measuredHeight(at: narrower), at: narrower)
            } else {
                rememberHeight(wideHeight, at: wide)
            }
        }
        return height
    }

    private func rememberHeight(_ height: CGFloat, at width: CGFloat) {
        guard width >= 64 else { return }
        if height == line {
            narrowestSingleLine = min(narrowestSingleLine, width)
        } else if height == 2 * line {
            widestWrapped = max(widestWrapped, width)
        }
    }

    func measuredHeight(at width: CGFloat) -> CGFloat {
        if container.size.width == width, let measuredHeight { return measuredHeight }
        layout(width: width)
        let used = manager.usedRect(for: container).height
        let height = max(line, (used / line).rounded() * line)
        measuredHeight = height
        return height
    }

    func completeLine(at width: CGFloat) -> CGRect? {
        guard storage.length > 0, width > 0 else { return nil }
        layout(width: width)
        let visible = manager.glyphRange(for: container)
        guard fullPreview == nil, visible.length == manager.numberOfGlyphs, inkRange(visible) == visible else { return nil }
        return manager.usedRect(for: container)
    }

    /// Draws the pills' tints, then the words, in `rect`.
    func draw(in rect: CGRect) {
        guard storage.length > 0, rect.width > 0 else { return }
        layout(width: rect.width)
        let visible = manager.glyphRange(for: container)
        for pill in pills {
            let glyphs = unsafe manager.glyphRange(forCharacterRange: pill.range, actualCharacterRange: nil)
            (pill.isOwnMention ? ownMentionFill : pillFill).setFill()
            drawPill(for: NSIntersectionRange(glyphs, visible), in: rect)
        }
        manager.drawGlyphs(forGlyphRange: visible, at: rect.origin)
    }

    /// A selection rectangle spans the line. The tint follows the layout manager's glyph baseline.
    private func drawPill(for glyphs: NSRange, in rect: CGRect) {
        guard glyphs.length > 0 else { return }
        unsafe manager.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
            let fragment = self.inkRange(NSIntersectionRange(glyphs, lineGlyphs))
            guard fragment.length > 0 else { return }
            let baseline = line.minY + self.manager.location(forGlyphAt: fragment.location).y
            let top = rect.minY + baseline - self.body.ascender - 1
            let height = self.body.ascender - self.body.descender + 2
            unsafe self.manager.enumerateEnclosingRects(
                forGlyphRange: fragment, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: self.container
            ) { box, _ in
                let tint = CGRect(x: rect.minX + box.minX - 2, y: top, width: box.width + 2, height: height)
                InlineMentionPill.fill(in: tint)
            }
        }
    }
}

/// An independent hit target over an Activity avatar, sender name, or inline mention.
private final class ActivityLinkView: SenderHitTargetView {
    private var link: ActivityFeedLink?
    private var row = ""
    private var hover: (String, ActivityFeedLink?, NSView) -> Void = { _, _, _ in }
    private var open: (String, ActivityFeedLink) -> Void = { _, _ in }
    private var pressed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    func show(_ link: ActivityFeedLink, row: String, frame: CGRect, label: String?, part: Part,
              hover: @escaping (String, ActivityFeedLink?, NSView) -> Void, open: @escaping (String, ActivityFeedLink) -> Void) {
        if self.row != row || self.link != link || self.frame != frame { disconnect() }
        self.row = row
        self.link = link
        self.frame = frame
        self.hover = hover
        self.open = open
        if self.part != part { self.part = part }
        setAccessibilityElement(label != nil)
        setAccessibilityRole(.link)
        setAccessibilityLabel(label)
    }

    func disconnect() {
        hover(row, nil, self)
        showUnderline(false)
        pressed = false
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) { leave() }

    private func follow(_ event: NSEvent) {
        guard unsafe window?.contentView?.hitTest(event.locationInWindow) === self else { leave(); return }
        showUnderline(true)
        hover(row, link, self)
    }

    private func leave() {
        showUnderline(false)
        hover(row, nil, self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { disconnect() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)), let link { open(row, link) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let link else { return false }
        open(row, link)
        return true
    }
}

/// The checkbox can take keyboard focus independently of its enclosing notification row.
private final class NotificationCheckbox: NSButton {
    /// The colours Slack's checkbox takes.
    var style = ActivityFeedStyle.system {
        didSet { needsDisplay = true }
    }

    var showsOutline = true {
        didSet { if showsOutline != oldValue { needsDisplay = true } }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard showsOutline || isHighlighted || state != .off || (unsafe window?.firstResponder === self) else { return }
        var ink = style
        if !isHighlighted { ink.checkboxFill = .clear }
        ActivitySelectSplit.drawCheckbox(state, in: bounds.insetBy(dx: 6, dy: 6), style: ink)
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " ",
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        if isEnabled, !event.isARepeat { performClick(self) }
    }
}
