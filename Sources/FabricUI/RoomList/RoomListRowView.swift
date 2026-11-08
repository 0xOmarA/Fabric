package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricSync

/// One conversation row of the list pane ([C34 Sidebar row], DESIGN.md 3.4.4): reused, manually framed, one
/// accessibility element reading "name, counts, state, preview".
///
/// The compact row (the default) is the 28 pt line of Slack's sidebar: the join-rule glyph (`number` or `lock`) or a
/// direct conversation's 20 pt avatar in an 18 pt column from x 16, the name 8 pt after it, Regular when read, Bold
/// when unread, Semibold when selected, and the trailing slot (degraded, not delivered, alerts hidden, then the count)
/// ending 16 pt from the trailing edge. The standard row is 64 pt: a 36 pt avatar, the name with its time on one
/// baseline and two lines of preview. The selection and hover pills are inset 8 pt from both sides, radius 6, in the
/// list roles; nothing on the row is vibrant or glass (2.9.5).
package final class RoomListRowView: NSTableRowView {
    /// The join-rule glyph of a compact room row.
    private let glyph = DecorativeImageView()
    /// The avatar: a direct conversation's in compact rows, every room's in standard rows.
    private var avatar = AvatarView(side: 20, surface: .listPane)
    /// The compact row's count tile, for a direct conversation with two or more others (C28, C34).
    private var countTile: CountTileView?
    /// The name.
    private let name = RowLabel()
    /// The grey suffix after the name ("removed", "banned").
    private let suffix = RowLabel()
    /// The standard row's time.
    private let time = RowLabel()
    /// The standard row's first preview line, which ends short of the trailing slot.
    private let preview = RowLabel()
    /// The standard row's second preview line, which runs to the trailing edge past the first line's trailing slot.
    private let previewTail = RowLabel()
    /// The trailing glyphs, in slot order.
    private var trailing: [TrailingMark] = []
    /// The trailing glyphs' views.
    private var trailingViews: [DecorativeImageView] = []
    /// The count pill, rebuilt when the row's state changes its colours.
    private var pill: CountPillView?
    /// The trailing dot (an invitation's or a muted unread room's).
    private var dot: UnreadDotView?

    /// The item shown.
    package private(set) var item: RoomListItem?
    /// The locale texts are formatted in.
    private var locale = Locale.autoupdatingCurrent
    /// The row density.
    package private(set) var density = RoomListDensity.compact
    /// The list size (the system's sidebar size).
    private var listSize = ListSize.medium
    /// The time shown on standard rows, formatted by the list.
    private var timeText = ""
    /// The standard row's preview text, which layout splits over its two lines.
    private var previewText = ""
    /// Whether the window is key, which picks the selected pill's colours.
    package var windowKey = WindowKeyState.key {
        didSet { if windowKey != oldValue { restyle() } }
    }
    /// Whether the pointer is over the row.
    package private(set) var hovered = false
    /// Whether accessibility focus sits on the row.
    private var accessibilityFocus = RowFocus.unfocused
    /// The avatar image the row subscribed to, released when the row shows another room or is reused.
    private var avatarImage = RowAvatarSubscription.none
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Told when accessibility focus moves onto or off the row.
    package var onAccessibilityFocus: (RowFocus) -> Void = { _ in }

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for view in [glyph, avatar, name, suffix, time, preview, previewTail] as [NSView] {
            addSubview(view)
        }
        // C34: the preview wraps by word onto a second line that runs to the trailing edge and truncates at its tail;
        // the first line ends short of the trailing slot. The break is the row's own (`PreviewLines`), so the first
        // line is clipped, never truncated.
        preview.lineBreakMode = .byClipping
        identifier = RoomListRowView.reuseIdentifier
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The pixels per point avatars are decoded for: a 2× display's, so they stay sharp on every Mac display (the server's
    /// `crop96` covers both densities).
    private static let avatarScale: CGFloat = 2

    /// The reuse identifier of room rows.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.row")

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// What the row's avatar shows (tests and diagnostics).
    package var avatarContent: AvatarContent {
        avatar.content
    }

    /// Whether the row shows the room's avatar image (tests and diagnostics).
    package var showsAvatarImage: Bool {
        if case .photo = avatar.content {
            return !avatar.isHidden
        }
        return false
    }

    /// The row's state for its marks: plain, selected in a key window, or selected in a window that is not key.
    package var markRow: MarkRow {
        guard isSelected else {
            return .unselected
        }
        return windowKey == .key ? .selected : .selectedInactive
    }

    /// The trailing dot drawn, if any (tests read it back).
    package var trailingDot: ListDot? {
        guard case .list(let dot, _)? = dot?.kind else {
            return nil
        }
        return dot
    }

    /// The name's weight as drawn (tests read it back).
    package var nameWeight: RowNameWeight {
        RowNameWeight(item: item, selected: isSelected)
    }

    /// The trailing slot's marks as laid out, in order (tests read them back).
    package var trailingMarks: [TrailingMark] {
        trailing
    }

    /// The opacity of the row's parts as drawn: the name, glyph, avatar, suffix and trailing glyphs, and the count pill
    /// (nil without one) (tests read it back).
    package var partOpacity: (parts: CGFloat, pill: CGFloat?) {
        (name.alphaValue * alphaValue, pill.flatMap { $0.isHidden ? nil : $0.alphaValue * alphaValue })
    }

    /// The number of preview lines the standard row lays out at its width, at most two (tests read it back).
    package var previewLines: Int {
        [preview, previewTail].filter { !$0.isHidden && !$0.stringValue.isEmpty }.count
    }

    /// The preview's lines as laid out, each with its frame (tests read them back).
    package var previewLineFrames: [(text: String, frame: NSRect)] {
        [preview, previewTail].filter { !$0.isHidden && !$0.stringValue.isEmpty }.map { ($0.stringValue, $0.frame) }
    }

    /// The colour the name draws in (tests read it back).
    package var nameColor: NSColor? {
        name.textColor
    }

    /// The pills' corner radius at the row's density (tests read it back).
    package var pillRadius: CGFloat {
        Self.pillRadius(density)
    }

    /// The frames of the parts as laid out, in the row's coordinates (tests read them back).
    package var partFrames: RowPartFrames {
        RowPartFrames(
            glyph: glyph.isHidden ? nil : glyph.frame, avatar: avatar.isHidden ? nil : avatar.frame, name: name.frame, pill: pill?.isHidden == false ? pill?.frame : nil,
            trailing: trailingViews.filter { !$0.isHidden }.map(\.frame), selection: selectionRect)
    }

    /// Shows `item` at `density` and `listSize`, its avatar image from `avatars` (its monogram until the image is
    /// decoded); `time` is the standard row's formatted time.
    package func configure(
        _ item: RoomListItem, density: RoomListDensity, listSize: ListSize = .medium, locale: Locale, time: String = "", avatars: any RoomAvatarImages
    ) {
        let previous = self.item
        self.item = item
        self.locale = locale
        self.listSize = listSize
        timeText = time
        let sideChanged = self.density != density || avatar.side != Self.avatarSide(density: density, listSize: listSize)
        self.density = density
        if sideChanged {
            avatar.removeFromSuperview()
            avatar = AvatarView(side: Self.avatarSide(density: density, listSize: listSize), surface: .listPane)
            addSubview(avatar)
        }
        let leading = RowLeading(item)
        if case .countTile(let count) = leading, density == .compact {
            if countTile?.listSize != listSize {
                countTile?.removeFromSuperview()
                let tile = CountTileView(count: count, listSize: listSize)
                addSubview(tile)
                countTile = tile
            }
            countTile?.update(count: count)
            countTile?.isHidden = false
        } else {
            countTile?.isHidden = true
        }
        avatar.mark = leading == .serverNotices ? .badge(.seal) : .none
        if sideChanged || previous?.id != item.id || previous?.avatar != item.avatar || previous?.title != item.title
            || previous?.directPeer != item.directPeer
        {
            releaseAvatar()
            let title = RoomListText.title(item.title, locale: locale)
            // A direct conversation shows its person's default avatar, the same as in their messages; the room ID only
            // while the person is not known.
            let person = item.directPeer?.rawValue ?? item.id.rawValue
            avatar.show(item.directness == .direct ? .defaultAvatar(userID: person) : .roomMonogram(roomID: item.id.rawValue, name: title))
            if case .media(let uri) = item.avatar, showsAvatar(of: item) {
                let pixels = Int((avatar.side * Self.avatarScale).rounded())
                let shown = item.id
                let token = avatars.subscribe(uri, pixels: pixels) { [weak self] image in
                    guard let self, self.item?.id == shown else {
                        return
                    }
                    self.avatar.show(.photo(image))
                }
                avatarImage = .subscribed(token, AvatarSourceReference(source: avatars))
            }
        }
        restyle()
    }

    /// The avatar's side at a density and list size: C34's compact 20 pt (18 small, 24 large), the standard row's 36 pt.
    static func avatarSide(density: RoomListDensity, listSize: ListSize) -> CGFloat {
        switch density {
        case .compact: FabricMetric.listRowAvatar(listSize)
        case .standard: 36
        }
    }

    /// Whether the row draws an avatar: always on standard rows; on compact rows a one-to-one direct conversation's,
    /// the server notices room's and a space invitation's (rooms keep their glyph even with a photo, and a direct
    /// conversation with two or more others shows its count tile, 3.4.4, C34).
    private func showsAvatar(of item: RoomListItem) -> Bool {
        switch RowLeading(item) {
        case .person, .serverNotices, .space: true
        case .glyph, .countTile: density == .standard
        }
    }

    /// What the compact row's leading slot shows (tests read it back): the glyph, an avatar, or the count tile.
    package var leadingSlot: RowLeading? {
        item.map(RowLeading.init)
    }

    /// Whether the compact row shows its count tile, and the number it holds (tests read it back).
    package var shownCountTile: Int? {
        countTile.flatMap { $0.isHidden ? nil : $0.count }
    }

    /// The mark drawn on the avatar's corner (tests read it back).
    package var avatarMark: AvatarMark {
        avatar.mark
    }

    /// Gives the avatar subscription back, to its source while that source is alive: a source that went has cancelled
    /// its reads and given its subscriptions back itself.
    private func releaseAvatar() {
        if case .subscribed(let token, let reference) = avatarImage {
            reference.source?.release(token)
        }
        avatarImage = .none
    }

    /// The selection changed: the name's weight and every colour follow.
    package override var isSelected: Bool {
        didSet { if isSelected != oldValue { restyle() } }
    }

    /// The selection takes the row's own pill, never the system's emphasis.
    package override var isEmphasized: Bool {
        didSet { needsDisplay = true }
    }

    /// Applies the texts, fonts and colours of the item in the row's state, then lays out.
    private func restyle() {
        guard let item else {
            return
        }
        let row = markRow
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let title = RoomListText.title(item.title, locale: locale)
        let weight = nameWeight
        name.font = FabricFont.font(weight.role, list: listSize)
        name.stringValue = title
        name.textColor = FabricColor.resolved(Self.nameRole(weight: weight, row: row), in: appearance).color
        let meta = FabricColor.resolved(row == .unselected ? .listMeta : Self.selectedTextRole(row), in: appearance).color
        suffix.stringValue = RoomListText.suffix(of: item) ?? ""
        suffix.isHidden = suffix.stringValue.isEmpty
        suffix.font = FabricFont.font(.listRowSuffix, list: listSize)
        suffix.textColor = meta
        time.stringValue = density == .standard ? timeText : ""
        time.isHidden = time.stringValue.isEmpty
        time.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        time.textColor = meta
        previewText = density == .standard ? RoomListText.preview(item.preview) : ""
        preview.isHidden = previewText.isEmpty
        previewTail.isHidden = true
        for line in [preview, previewTail] {
            line.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
            line.textColor = FabricColor.resolved(row == .unselected ? .listText : Self.selectedTextRole(row), in: appearance).color
        }
        let glyphRole: ThemeColourRole = row == .unselected ? (weight == .unread ? .listTextUnread : .listMeta) : Self.selectedTextRole(row)
        glyph.image = FabricSymbol.image(SymbolUse(item.access == .open ? .number : .lock, FabricMetric.listValue(.listRoomGlyph, listSize), weight == .read ? .regular : .semibold))
        glyph.contentTintColor = FabricColor.resolved(glyphRole, in: appearance).color
        let avatarShown = showsAvatar(of: item)
        let tileShown = countTile.map { !$0.isHidden } ?? false
        glyph.isHidden = avatarShown || tileShown
        avatar.isHidden = !avatarShown
        avatar.surface =
            switch row {
            case .unselected: .listPane
            case .selected: .listSelected
            case .selectedInactive: .listSelectedInactive
            }
        trailing = TrailingMark.marks(of: item)
        trailingViews.forEach { $0.removeFromSuperview() }
        trailingViews = trailing.map { mark in
            let view = DecorativeImageView()
            view.image = FabricSymbol.image(SymbolUse(mark.symbol, FabricMetric.listValue(.listTrailingGlyph, listSize)))
            view.contentTintColor = FabricColor.resolved(row == .unselected ? mark.role : Self.selectedTextRole(row), in: appearance).color
            addSubview(view)
            return view
        }
        let mark = Self.countMark(of: item)
        if pill?.style != .list(row) || pill?.listSize != listSize {
            pill?.removeFromSuperview()
            let made = CountPillView(style: .list(row), count: 0, listSize: listSize)
            addSubview(made)
            pill = made
        }
        pill?.locale = locale
        pill?.show(mark)
        let dotKind = Self.dot(of: item).map { DotKind.list($0, on: row) }
        if dot?.kind != dotKind {
            dot?.removeFromSuperview()
            dot = dotKind.map { UnreadDotView(kind: $0) }
            dot.map(addSubview)
        }
        // C34: a muted or held row dims everything but its count pill, and draws at full opacity while selected; the
        // row view itself stays opaque, so the selection and hover pills keep their colours.
        let dimmed = Self.muted(item) && row == .unselected ? CGFloat(FabricTheme.current.listMuted.value(in: appearance)) : 1
        for view in [glyph, avatar, name, suffix, time, preview, previewTail] as [NSView] + trailingViews + [dot, countTile].compactMap({ $0 }) {
            view.alphaValue = dimmed
        }
        pill?.alphaValue = 1
        needsLayout = true
        needsDisplay = true
    }

    /// The count a row shows (C29): its highlight count as "@ 2", otherwise its notification count; a row with
    /// alerts hidden shows only a highlight count (its other unread states are the hollow dot), a held row none.
    static func countMark(of item: RoomListItem) -> CountMark {
        guard item.standing == .member else {
            return .none
        }
        let mark = CountMark(item.badge)
        guard item.alerts == .hidden else {
            return mark
        }
        if case .mention = mark {
            return mark
        }
        return .none
    }

    /// Whether a row draws at `listMuted`: alerts hidden, or a held row (3.4.4).
    static func muted(_ item: RoomListItem) -> Bool {
        if case .held = item.standing {
            return true
        }
        return item.alerts == .hidden
    }

    /// The trailing dot of a row without a count: an invitation's 8 pt dot, or a muted unread room's hollow dot; never
    /// on a held or knocked row (3.4.4).
    static func dot(of item: RoomListItem) -> ListDot? {
        guard item.standing == .member else {
            return nil
        }
        if item.section == .invites {
            return .invitation
        }
        guard item.alerts == .hidden else {
            return nil
        }
        switch item.badge {
        case .notify, .quiet, .markedUnread: return .hollow
        case .highlight, .none, .notCounted: return nil
        }
    }

    /// The name's colour role.
    static func nameRole(weight: RowNameWeight, row: MarkRow) -> ThemeColourRole {
        switch row {
        case .unselected: weight == .unread ? .listTextUnread : .listText
        case .selected, .selectedInactive: selectedTextRole(row)
        }
    }

    /// The text role of a selected row.
    static func selectedTextRole(_ row: MarkRow) -> ThemeColourRole {
        row == .selectedInactive ? .listSelectedInactiveText : .listSelectedText
    }

    /// The pill the selection and hover draw in: inset 8 pt from both sides of the pane and 1 pt from the row's top
    /// and bottom (C34: 1 to 27 pt on a compact row, 1 to 63 pt on a standard one).
    var selectionRect: NSRect {
        let inset = FabricMetric[.listRowInset]
        return NSRect(x: inset, y: 1, width: max(bounds.width - 2 * inset, 0), height: max(bounds.height - 2, 0))
    }

    /// The selected pill in `listSelected`, or `listSelectedInactive` while the window is not key.
    package override func drawSelection(in dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        FabricColor.resolved(windowKey == .key ? .listSelected : .listSelectedInactive, in: appearance).color.setFill()
        NSBezierPath(roundedRect: selectionRect, xRadius: pillRadius, yRadius: pillRadius).fill()
    }

    /// The hover pill in `listHover`; nothing else: the pane's wash shows through.
    package override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !isSelected else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        FabricColor.resolved(.listHover, in: appearance).color.setFill()
        NSBezierPath(roundedRect: selectionRect, xRadius: pillRadius, yRadius: pillRadius).fill()
    }

    /// No separators between rows.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// The pills' radius: 2.4's `listPillRadius` (6) on compact rows, 8 on standard rows (C34).
    static func pillRadius(_ density: RoomListDensity) -> CGFloat {
        switch density {
        case .compact: MetricToken.listPillRadius.numbers[0]
        case .standard: 8
        }
    }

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

    /// The pointer entered the row.
    package override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    /// The pointer left the row.
    package override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    /// Frames the parts (3.4.4's geometry).
    package override func layout() {
        super.layout()
        guard item != nil else {
            return
        }
        switch density {
        case .compact: layoutCompact()
        case .standard: layoutStandard()
        }
    }

    /// The compact row: the glyph column from x 16, 18 pt wide; the name 8 pt after it; the trailing slot ending 16 pt
    /// from the trailing edge, glyphs 4 pt apart, the count last.
    private func layoutCompact() {
        let height = bounds.height
        let column = MetricToken.listGlyphColumn.numbers
        let columnWidth = column[1] - column[0]
        let side = avatar.side
        avatar.frame = NSRect(x: column[0] + (columnWidth - side) / 2, y: ((height - side) / 2).rounded(), width: side, height: side)
        if let countTile {
            let tileSide = countTile.frame.width
            countTile.frame = NSRect(x: column[0] + (columnWidth - tileSide) / 2, y: ((height - tileSide) / 2).rounded(), width: tileSide, height: tileSide)
        }
        if let image = glyph.image {
            let size = image.size
            glyph.frame = NSRect(x: column[0] + (columnWidth - size.width) / 2, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
        }
        let nameX = column[0] + columnWidth + 8
        let trailingEnd = layoutTrailing(centreY: height / 2)
        name.sizeToFit()
        suffix.sizeToFit()
        let lineHeight = name.frame.height
        let suffixWidth = suffix.isHidden ? 0 : suffix.frame.width + FabricMetric[.listSuffixGap]
        let available = max(trailingEnd - 8 - nameX - suffixWidth, 0)
        name.frame = NSRect(x: nameX, y: ((height - lineHeight) / 2).rounded(), width: min(name.frame.width, available), height: lineHeight)
        suffix.frame = NSRect(
            x: name.frame.maxX + FabricMetric[.listSuffixGap], y: name.frame.minY + (lineHeight - suffix.frame.height) / 2 + 0.5, width: suffix.frame.width,
            height: suffix.frame.height)
    }

    /// The standard row: the 36 pt avatar at x 16, top 10; the name and the time on one line, two lines of preview
    /// under it.
    private func layoutStandard() {
        let side = avatar.side
        let leading: CGFloat = 16
        avatar.frame = NSRect(x: leading, y: 10, width: side, height: side)
        let textX = leading + side + 10
        let trailingInset = FabricMetric[.listTrailingInset]
        time.sizeToFit()
        time.frame.origin = NSPoint(x: bounds.width - trailingInset - time.frame.width, y: 11)
        name.sizeToFit()
        suffix.sizeToFit()
        let nameEnd = (time.isHidden ? bounds.width - trailingInset : time.frame.minX - 8)
        let suffixWidth = suffix.isHidden ? 0 : suffix.frame.width + FabricMetric[.listSuffixGap]
        name.frame = NSRect(x: textX, y: 9, width: min(name.frame.width, max(nameEnd - textX - suffixWidth, 0)), height: name.frame.height)
        time.frame.origin.y = name.frame.maxY - time.frame.height - 1
        suffix.frame.origin = NSPoint(x: name.frame.maxX + FabricMetric[.listSuffixGap], y: name.frame.maxY - suffix.frame.height - 0.5)
        let slotStart = layoutTrailing(centreY: 40)
        let edge = bounds.width - trailingInset
        let firstEnd = slotStart < edge ? slotStart - 8 : edge
        let font = preview.font ?? FabricFont.font(size: 13, weight: .regular, design: .standard)
        let inset = 2 * Self.labelPadding
        let lines = PreviewLines.split(previewText, font: font, firstWidth: max(firstEnd - textX - inset, 0))
        preview.stringValue = lines.first
        previewTail.stringValue = lines.second ?? ""
        preview.isHidden = lines.first.isEmpty
        previewTail.isHidden = lines.second == nil
        let top = name.frame.maxY + 1
        preview.frame = NSRect(x: textX, y: top, width: max(firstEnd - textX, 0), height: Self.previewLineHeight)
        previewTail.frame = NSRect(x: textX, y: top + Self.previewLineHeight, width: max(edge - textX, 0), height: Self.previewLineHeight)
    }

    /// The preview's line height (C34: 13/17).
    private static let previewLineHeight: CGFloat = 17
    /// The padding a label's cell keeps on each side of its text.
    private static let labelPadding: CGFloat = 2

    /// Lays the trailing slot out from the trailing inset leftwards around `centreY` (the count last, the glyphs before
    /// it in slot order, 4 pt apart), dropping droppable glyphs while the name would get less than 80 pt; returns the
    /// slot's leading edge.
    private func layoutTrailing(centreY: CGFloat) -> CGFloat {
        var x = bounds.width - FabricMetric[.listTrailingInset]
        if let pill, !pill.isHidden {
            let size = pill.fittingSize
            pill.frame = NSRect(x: x - size.width, y: (centreY - size.height / 2).rounded(), width: size.width, height: size.height)
            x = pill.frame.minX - FabricMetric[.listTrailingGap]
        } else if let dot {
            let side = dot.kind.diameter
            dot.frame = NSRect(x: x - side, y: (centreY - side / 2).rounded(), width: side, height: side)
            x = dot.frame.minX - FabricMetric[.listTrailingGap]
        }
        let nameX = density == .compact ? MetricToken.listGlyphColumn.numbers[1] + 8 : 62
        let kept = TrailingMark.kept(trailing, slotWidth: { marks in CGFloat(marks.count) * 18 }, available: x - nameX)
        for (mark, view) in zip(trailing, trailingViews).reversed() {
            guard kept.contains(mark), let image = view.image else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = NSRect(x: x - image.size.width, y: (centreY - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height)
            x = view.frame.minX - FabricMetric[.listTrailingGap]
        }
        return x
    }

    /// The row's label.
    package override func accessibilityLabel() -> String? {
        item.map { RoomListText.accessibilityLabel(of: $0, locale: locale) }
    }

    /// Whether accessibility focus sits on the row.
    package override func isAccessibilityFocused() -> Bool {
        accessibilityFocus == .focused
    }

    /// Records accessibility focus set by an assistive application.
    package override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        accessibilityFocus = accessibilityFocused ? .focused : .unfocused
        onAccessibilityFocus(accessibilityFocus)
    }

    /// Forgets the item and its avatar before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        releaseAvatar()
        item = nil
        hovered = false
        accessibilityFocus = .unfocused
    }

    /// A row the table lets go of without reusing it gives its avatar back too, so no avatar interest outlives its row
    /// (C78, CR-W13-170).
    isolated deinit {
        releaseAvatar()
    }
}

/// The weight a row's name draws in (3.4.4): Regular when read, Bold when unread with alerts on, Semibold when
/// selected (Bold while also unread). A row with alerts hidden or a held row never turns Bold.
nonisolated package enum RowNameWeight: Sendable, Equatable {
    /// Regular, `listText`.
    case read
    /// Bold, `listTextUnread`.
    case unread
    /// Semibold, the selected text role.
    case selected
    /// Bold on the selected pill.
    case selectedUnread

    /// The weight of `item`'s name.
    init(item: RoomListItem?, selected: Bool) {
        let bold = item.map(Self.isBold) ?? false
        switch (selected, bold) {
        case (true, true): self = .selectedUnread
        case (true, false): self = .selected
        case (false, true): self = .unread
        case (false, false): self = .read
        }
    }

    /// Whether a row reads Bold: unread with alerts on (3.5.3: a notification or highlight count above 0, or marked
    /// unread) or an invitation; never a quiet unread (unread messages that do not notify), so the rows agree with the
    /// rail's counts; never with alerts hidden, held or knocked.
    static func isBold(_ item: RoomListItem) -> Bool {
        guard item.standing == .member, item.alerts == .shown else {
            return false
        }
        if item.section == .invites {
            return true
        }
        switch item.badge {
        case .highlight, .notify, .markedUnread: return true
        case .quiet, .none, .notCounted: return false
        }
    }

    /// The text role.
    var role: TextRole {
        switch self {
        case .read: .listRow
        case .unread, .selectedUnread: .listRowUnread
        case .selected: .listRowSelected
        }
    }
}

/// A glyph of the compact row's trailing slot (3.4.4), in slot order.
nonisolated package enum TrailingMark: Sendable, Hashable {
    /// Degraded federation: `exclamationmark.triangle` in `listMeta`.
    case degraded
    /// Not delivered: `exclamationmark.circle.fill` in `listFailure`.
    case notDelivered
    /// Alerts hidden: `bell.slash` in `listMeta`.
    case alertsHidden

    /// The marks `item` carries, in slot order.
    static func marks(of item: RoomListItem) -> [TrailingMark] {
        var marks: [TrailingMark] = []
        if case .degraded = item.health {
            marks.append(.degraded)
        }
        if item.sendQueue == .failed {
            marks.append(.notDelivered)
        }
        if item.alerts == .hidden {
            marks.append(.alertsHidden)
        }
        return marks
    }

    /// Whether the mark drops when the name would get less than 80 pt (`bell.slash` drops; not delivered and degraded
    /// never do).
    var drops: Bool {
        self == .alertsHidden
    }

    /// The marks kept when `available` points lie between the name's start and the count: droppable ones go while
    /// the name would get less than 80 pt.
    static func kept(_ marks: [TrailingMark], slotWidth: ([TrailingMark]) -> CGFloat, available: CGFloat) -> [TrailingMark] {
        var kept = marks
        while available - slotWidth(kept) < 80, let index = kept.lastIndex(where: \.drops) {
            kept.remove(at: index)
        }
        return kept
    }

    /// The symbol.
    var symbol: SymbolName {
        switch self {
        case .degraded: .exclamationmarkTriangle
        case .notDelivered: .exclamationmarkCircleFill
        case .alertsHidden: .bellSlash
        }
    }

    /// The role on an unselected row.
    var role: ThemeColourRole {
        switch self {
        case .degraded, .alertsHidden: .listMeta
        case .notDelivered: .listFailure
        }
    }
}

/// The laid-out frames of a row's parts.
package struct RowPartFrames: Equatable {
    /// The join-rule glyph, when shown.
    package let glyph: NSRect?
    /// The avatar, when shown.
    package let avatar: NSRect?
    /// The name.
    package let name: NSRect
    /// The count pill, when shown.
    package let pill: NSRect?
    /// The trailing glyphs shown.
    package let trailing: [NSRect]
    /// The selection and hover pill.
    package let selection: NSRect
}

/// A one-line label of a row: not editable, not an accessibility element (the row speaks for itself), truncating.
final class RowLabel: NSTextField {
    /// Whether clicks pass through the label to the view below it (the list header's space name over its button).
    var passesClicks = false

    /// The label, unless clicks pass through it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        passesClicks ? nil : super.hitTest(point)
    }

    /// An empty label.
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        maximumNumberOfLines = 1
        cell?.truncatesLastVisibleLine = true
        setAccessibilityElement(false)
    }

    /// Labels are built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}

/// What a compact row's leading slot shows (C34): the join rule's glyph for a room; the person's avatar for a
/// one-to-one direct conversation; the count tile for an unnamed direct conversation with two or more others (its
/// title lists them, `otherMembers`); the server notices room's monogram with the seal badge; a space invitation's
/// avatar.
nonisolated package enum RowLeading: Sendable, Equatable {
    /// `number` or `lock`.
    case glyph(RoomAccessGlyph)
    /// The person's avatar.
    case person
    /// The count tile with the number of other members.
    case countTile(Int)
    /// The monogram with the `checkmark.seal.fill` badge.
    case serverNotices
    /// The space's avatar or monogram.
    case space
}

extension RowLeading {
    /// The leading slot of `item`.
    package init(_ item: RoomListItem) {
        if item.section == .serverNotices {
            self = .serverNotices
        } else if item.kind == .space {
            self = .space
        } else if item.directness == .direct {
            if let others = item.otherMembers, others >= 2 {
                self = .countTile(others)
            } else {
                self = .person
            }
        } else {
            self = .glyph(item.access)
        }
    }
}

/// The standard row's two preview lines (C34): the first breaks by word to fit the width left of the trailing slot,
/// and the second takes the rest, on one line that runs to the trailing edge and truncates at its tail.
nonisolated enum PreviewLines {
    /// `text` split at the word break that fits `firstWidth` in `font`: the first line, and the rest when any is left.
    static func split(_ text: String, font: NSFont, firstWidth: CGFloat) -> (first: String, second: String?) {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !flat.isEmpty else {
            return ("", nil)
        }
        let attributed = NSAttributedString(string: flat, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed as CFAttributedString)
        let utf16 = flat.utf16
        let fits = max(CTTypesetterSuggestLineBreak(typesetter, 0, Double(firstWidth)), 1)
        guard fits < utf16.count, let index = String.Index(utf16.index(utf16.startIndex, offsetBy: fits), within: flat) else {
            return (flat, nil)
        }
        let first = String(flat[..<index]).trimmingCharacters(in: .whitespaces)
        let second = String(flat[index...]).trimmingCharacters(in: .whitespaces)
        return (first, second.isEmpty ? nil : second)
    }
}

/// The avatar subscription of a row.
enum RowAvatarSubscription {
    /// None.
    case none
    /// Subscribed with this token to the referenced source.
    case subscribed(MediaInterestToken, AvatarSourceReference)
}

/// A row's reference to the avatar source it subscribed to: weak, because the source belongs to the account's session
/// and a row view can outlive it (AppKit may keep a table that had keyboard focus after its window went). A strong
/// reference would keep the source alive, and with it every read it runs (C77, CR-W13-170).
struct AvatarSourceReference {
    /// The source while its owner holds it.
    weak var source: (any RoomAvatarImages)?
}

/// How tall room rows are (ES 1.8.4; DESIGN.md 3.4.4).
nonisolated package enum RoomListDensity: Sendable, Equatable {
    /// 64 pt rows with the time and two preview lines (Settings: Use Compact Rows off).
    case standard
    /// The default: 28 pt rows with the name alone (24 small, 32 large).
    case compact

    /// The row height at `listSize`.
    package func rowHeight(_ listSize: ListSize = .medium) -> CGFloat {
        switch self {
        case .standard: 64
        case .compact: FabricMetric.listRowPitch(listSize)
        }
    }
}
