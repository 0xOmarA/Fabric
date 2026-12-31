package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPlatform
package import FabricPresentation
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
package import FabricSync
internal import FabricTextLayout

/// In Find, the result acts on release and can be cancelled by dragging off it.
private final class DirectMatchButton: SearchSuggestionControl {
    override func draw(_ dirtyRect: NSRect) {
        guard held else { return }
        FabricColor.color(.suggestionPressed).setFill()
        bounds.fill()
    }
}

/// One navigation row of the list pane ([C34 Sidebar row], DESIGN.md 3.4.4): reused, manually framed, one
/// accessibility element reading "name, counts, state, preview".
///
/// The compact row (the default) is the 28 pt line of Slack's sidebar: the join-rule glyph (`number` or `lock`) or
/// a direct conversation's 16 pt avatar centred in the 16 pt column from x 32 inside the pane's rim, the name from x 56,
/// Regular when read,
/// Black when unread, and the trailing slot (degraded, not delivered, then the count) ending 16 pt from the trailing
/// edge. A row with alerts hidden is dimmed with `bell.slash` 10 pt after its name, as Slack's muted channels. The
/// standard row is Slack's list with previews (its DMs list, sidebar/009 and 011): as tall as its preview
/// (`StandardRowGeometry`), a 36 pt avatar at (16, 16), the name at x 60 with its 13 pt time and count on its line at
/// the trailing end, up to two 15 pt preview lines on a 21 pt pitch under it, a hairline between rows, and full-width
/// square selection and hover fills; under the pointer Slack's actions bar (`RowActionsBar`) lies over its trailing end in
/// place of the time, its More actions opening the row's menu. The compact row's selection and hover pills fill the
/// row's height, inset 8 pt from both sides, radius 6, in the list roles; nothing on the row is vibrant or glass (2.9.5).
package final class RoomListRowView: NSTableRowView, HoverLook {
    /// State colors follow the list's destination independently of density and reuse.
    package var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { restyle() } }
    }
    /// The join-rule glyph of a compact room row.
    private let glyph = DecorativeImageView()
    /// The avatar: a direct conversation's in compact rows, every room's in standard rows.
    private var avatar = AvatarView(side: ListSize.medium.avatarSide, surface: .listPane)
    /// The group glyph, for a direct conversation with two or more others: Slack's group DM mark, the first other
    /// member's avatar (their photo when they have one) with the count, at the row's avatar size (C34).
    private var countTile: GroupGlyphView?
    /// A standard row's two-member stack for a group conversation without a photo (C28 rule 2, C-142); compact rows keep
    /// the count tile.
    private var memberStack: MemberStackView?
    /// Whether the conversation holds an unsent draft, in the room or one of its threads (C-241).
    private var hasDraft = false
    var resumeDraft: ((RoomId) -> Void)?
    private var draftButton: IconButton?
    /// The name.
    private let name = RowLabel()
    /// The full title used to fit the compact label again when the pane changes width.
    private var roomTitle = ""
    /// The grey suffix after the name ("removed", "banned").
    private let suffix = RowLabel()
    /// Only rows with previews need the date and the two lines below the name.
    private struct PreviewLabels {
        let time = RowLabel()
        let first = RowLabel()
        let second = RowLabel()

        var all: [RowLabel] { [time, first, second] }
    }
    private var previewLabels: PreviewLabels?
    /// A standard row's wrapped name's lines after its first.
    private var nameTails: [RowLabel] = []
    /// The progress or refusal of the current invitation's decline.
    package private(set) var invitationDeclineStatus: InvitationDeclineStatus?
    /// The trailing glyphs, in slot order.
    private var trailing: [TrailingMark] = []
    /// The trailing glyphs' views.
    private var trailingViews: [DecorativeImageView] = []
    /// `bell.slash` after the name of a row with alerts hidden.
    private let muteMark = DecorativeImageView()
    /// The count pill, rebuilt when the row's state changes its colours.
    private var pill: CountPillView?
    /// The trailing dot (an invitation's or a muted unread room's).
    private var dot: UnreadDotView?

    /// The displayed conversation, cleared on reuse.
    package private(set) var item: RoomListItem?
    /// The account whose photo subscriptions this row consumes.
    private weak var photoSource: (any RoomAvatarImages)?
    /// How many times the row was configured: a row whose conversation did not change keeps its count across an update
    /// (tests read it).
    package private(set) var configurationCount = 0
    /// The locale texts are formatted in.
    private var locale = Locale.autoupdatingCurrent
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
    /// An explicit display contrast for offscreen rendering. A window's effective appearance still supplies its contrast.
    package var contrast = ContrastSetting.standard {
        didSet { if contrast != oldValue { restyle() } }
    }
    /// Whether the pointer is over the row.
    package private(set) var hovered = false
    /// Whether the row holds the list's keyboard cursor: the list has keyboard focus and the row is the selected one
    /// (C34: the `listFocusRing` ring).
    package var keyboardFocused = false {
        didSet { if keyboardFocused != oldValue { needsDisplay = true } }
    }
    /// Whether accessibility focus sits on the row.
    private var accessibilityFocus = RowFocus.unfocused
    /// Find uses the same single accessibility target and the same preview as
    /// the inbox. A pointer press can be withdrawn before opening the DM.
    private var choice: DirectMatchButton?
    var findControl: NSView? { choice }
    var findResult: Bool {
        get { choice != nil }
        set {
            guard newValue != findResult else { return }
            if newValue {
                let button = DirectMatchButton(frame: bounds)
                button.identifier = Self.actionsIdentifier
                button.autoresizingMask = [.width, .height]
                button.hideFromVoiceOver()
                button.pressed = { [weak self] in _ = self?.onPress() }
                addSubview(button)
                choice = button
            } else {
                choice?.removeFromSuperview()
                choice = nil
            }
        }
    }

    /// Shows or drops the hover look; the room list's one tracker decides which row has it (`HoverTracker`).
    package func showHover(_ hovered: Bool) {
        guard hovered != self.hovered else {
            return
        }
        self.hovered = hovered
        needsDisplay = true
        showActions()
    }
    /// Told when accessibility focus moves onto or off the row.
    package var onAccessibilityFocus: (RowFocus) -> Void = { _ in }
    /// The element VoiceOver reads and presses for the row: its name, its press, which opens the conversation as a
    /// click does (ES 1.8.9), and its accessibility focus.
    package let pressTarget = RowPressTarget()
    /// Told when an assistive application presses the row (VoiceOver's VO-Space); answers whether it opened the row's
    /// conversation.
    package var onPress: () -> Bool = { false }
    /// Told the lines a standard row's name wraps onto at its width when its height holds another number, which the
    /// list measured without the row's trailing marks.
    package var onNameLines: ((Int, CGFloat) -> Void)?

    /// Slack's actions bar over the hovered row of the list with previews (C34), made the first time the row shows it.
    private var actionsBar: RowActionsBar?
    /// The same read/unread command as the leading swipe, available without opening the DM.
    package var readAction: RowSwipe? {
        didSet {
            guard oldValue?.kind != readAction?.kind else { return }
            actionsBar?.removeFromSuperview()
            actionsBar = nil
            showActions()
            needsLayout = true
        }
    }
    /// What the bar's More actions does, given the button to open the row's menu from; nil for a row without the bar.
    package var onMore: ((NSView) -> Void)? {
        didSet { showActions() }
    }
    /// Whether the bar stays wherever the pointer goes, while the menu its More actions opened shows, as Slack keeps it.
    package var holdsActions = false {
        didSet {
            if holdsActions != oldValue { showActions() }
        }
    }
    /// The identifier of the actions bar and its buttons, by which the list lets them take their own clicks.
    package static let actionsIdentifier = NSUserInterfaceItemIdentifier("roomList.row.actions")

    /// Whether the row shows its actions bar: a conversation of the list with previews that offers it, hovered or holding
    /// the menu its More actions opened, and not part way through a swipe.
    package var showsActions: Bool {
        onMore != nil && density == .standard && item != nil && swipeActionsView == nil && (hovered || holdsActions)
    }

    /// The actions bar's box and buttons while it shows, the box in the row's coordinates (tests read them back).
    package var shownActions: (box: NSRect, buttons: [NSButton])? {
        guard let actionsBar, !actionsBar.isHidden else { return nil }
        return (actionsBar.convert(actionsBar.box, to: self), actionsBar.buttons.compactMap { $0 as? NSButton })
    }

    /// The actions bar's box in the window while it shows, for the menu its More actions opens under it.
    package var actionsBoxInWindow: NSRect? {
        guard let actionsBar, !actionsBar.isHidden else { return nil }
        return actionsBar.convert(actionsBar.box, to: nil)
    }

    /// Shows the actions bar over every other part of the row, or takes it away; layout places it and hides the time.
    private func showActions() {
        guard showsActions else {
            guard let actionsBar, !actionsBar.isHidden else { return }
            actionsBar.isHidden = true
            needsLayout = true
            return
        }
        let made = actionsBar == nil
        let bar = actionsBar ?? makeActionsBar()
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        let row = inkRow(in: appearance)
        let ink = sidebarPalette.color(row == .unselected ? .listText : Self.selectedTextRole(row), in: appearance)
        let strong = sidebarPalette.color(row == .unselected ? .listTextUnread : Self.selectedTextRole(row), in: appearance)
        for case let button as IconButton in bar.buttons {
            button.colours = IconButtonColours(
                ink: ink, hoverInk: strong, hover: strong.withAlphaComponent(0.10), pressed: strong.withAlphaComponent(0.19))
        }
        if subviews.last !== bar {
            addSubview(bar, positioned: .above, relativeTo: nil)
        }
        if made || bar.isHidden {
            bar.isHidden = false
            needsLayout = true
        }
    }

    /// Keep full-size targets on the name line without another floating card over the conversation.
    private func makeActionsBar() -> RowActionsBar {
        func button(_ image: NSImage, _ label: String, _ selector: Selector) -> IconButton {
            let button = IconButton(image: image, tint: .messageActionGlyph, label: label, shape: .messageAction)
            button.identifier = Self.actionsIdentifier
            button.target = self
            button.action = selector
            return button
        }
        var buttons: [IconButton] = []
        if let kind = readAction?.kind {
            let glyph: IconOutline = kind == .markRead ? .markSelectedRead : .markAsUnread
            buttons.append(button(glyph.image(), kind.title, #selector(readClicked(_:))))
        }
        buttons.append(button(RowActionsBar.moreGlyph(), L10n.sidebarRowMoreActions(), #selector(moreClicked(_:))))
        let bar = RowActionsBar(buttons: buttons, fill: .clear, ring: .clear)
        bar.identifier = Self.actionsIdentifier
        actionsBar = bar
        return bar
    }

    /// Marks the conversation from its preview without opening the room.
    @objc private func readClicked(_ sender: NSButton) {
        guard sender === actionsBar?.buttons.first, showsActions else { return }
        readAction?.perform()
    }

    /// More actions: the list opens the row's menu from the button.
    @objc private func moreClicked(_ sender: NSButton) {
        onMore?(sender)
    }

    /// The exposed command strip. A closed row mounts no controls.
    package private(set) var swipeActionsView: RowSwipeActionsView?
    /// The writing-relative edge held by the current gesture.
    private(set) var swipeEdge: NSTableView.RowActionEdge?
    /// Horizontal drag distance, clamped to the action width.
    private var swipeReveal: CGFloat = 0
    /// Restores the platform's original clipping policy when the gesture closes.
    private var clipsBeforeSwipe: Bool?
    /// The width the translated commands can occupy without taking over the whole row.
    var swipeWidth: CGFloat {
        let nameX = density == .compact ? Self.compactNameX(rowWidth: bounds.width) : StandardRowGeometry.textX - SidebarRowMetrics.labelPadding
        let leading = swipeEdge == .leading
        let titleInset = nameX + (leading ? 0 : 2 - swipeTravel)
        return swipeActionsView?.width(in: swipeLane.maxX - bounds.minX, titleInset: titleInset) ?? 0
    }

    /// The lane the actions open in: the row's plate, so the actions take its inset and its corners (the owner's
    /// report 6 of 2026-11-22: actions running past the plate to the pane's edge looked arbitrary beside the row).
    private var swipeLane: CGRect {
        conversationPlate.fillRect
    }

    /// A compact room's glyph stops just inside the row plate as the action edge continues its reveal.
    private var swipeTravel: CGFloat { 14 }

    /// Mounts only the commands this room offers, in visual order on the exposed edge.
    func installSwipe(actions: [RowSwipe], edge: NSTableView.RowActionEdge, perform: @escaping (RowSwipeKind) -> Void) {
        removeSwipe()
        swipeEdge = edge
        let reverse = userInterfaceLayoutDirection == .rightToLeft
        let ordered = reverse ? Array(actions.reversed()) : actions
        let strip = RowSwipeActionsView(actions: ordered.map { action in
            action.buttonAction { perform(action.kind) }
        }, font: SidebarRowMetrics.swipeTitleFont, cornerRadius: conversationPlate.radius)
        swipeActionsView = strip
        clipsBeforeSwipe = clipsToBounds
        clipsToBounds = true
        addSubview(strip, positioned: .above, relativeTo: nil)
        showActions()
    }

    /// Moves the content and actions together to the gesture's current reveal position.
    func revealSwipe(at distance: CGFloat) {
        swipeReveal = min(max(distance, 0), swipeWidth)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Drops action controls and restores the original conversation layout.
    func removeSwipe() {
        guard let swipeActionsView else { return }
        swipeActionsView.removeFromSuperview()
        self.swipeActionsView = nil
        swipeEdge = nil
        swipeReveal = 0
        if let clipsBeforeSwipe { clipsToBounds = clipsBeforeSwipe }
        clipsBeforeSwipe = nil
        showActions()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// A native action button under the point, within the actual visible strip.
    func swipeButton(atWindowPoint point: CGPoint) -> NSButton? {
        let local = convert(point, from: nil)
        guard bounds.contains(local), let strip = swipeActionsView, strip.frame.contains(local) else { return nil }
        return strip.button(at: strip.convert(local, from: self))
    }

    /// Moves the command surface with the gesture. The row's existing glyph stays whole and the name fits from its start.
    private func layoutSwipe() {
        guard let strip = swipeActionsView, let swipeEdge else { return }
        let width = swipeWidth
        strip.isHidden = swipeReveal == 0 || width == 0
        guard !strip.isHidden else { return }
        let reveal = RowSwipeActionsView.Reveal(
            in: swipeLane, leading: swipeEdge == .leading, width: width, distance: swipeReveal,
            travel: swipeTravel, gap: 2)
        for view in placed where !view.isHidden {
            view.frame = reveal.frame(for: view.frame, truncates: view is NSTextField)
        }
        strip.frame = LayoutMirror(self)(reveal.actions)
    }

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for view in [glyph, avatar, name, suffix, muteMark] as [NSView] {
            addSubview(view)
        }
        identifier = RoomListRowView.reuseIdentifier
        // VoiceOver reads and presses the row through its target (`RowPressTarget`): a press on the cell AppKit makes
        // of the row view answers failure out of process although it acts.
        pressTarget.install(in: self)
        pressTarget.role = .cell
        pressTarget.read = { [weak self] in self?.spokenLabel }
        pressTarget.press = { [weak self] in self?.onPress() ?? false }
        pressTarget.focused = { [weak self] in self?.accessibilityFocus == .focused }
        pressTarget.onFocus = { [weak self] focused in
            guard let self else {
                return
            }
            accessibilityFocus = focused ? .focused : .unfocused
            onAccessibilityFocus(accessibilityFocus)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.row")

    /// The larger avatar and preview labels can stay installed between visits to DMs.
    static let previewReuseIdentifier = NSUserInterfaceItemIdentifier("roomList.preview")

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
        guard showsSelection else {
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
        RowNameWeight(item: item, selected: showsSelection)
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
        previewLineFrames.count
    }

    /// The grey text after the name, empty for none (tests read it back).
    package var suffixText: String {
        suffix.isHidden ? "" : suffix.stringValue
    }

    /// The name's lines as laid out (tests read them back).
    package var nameLines: [String] {
        [name.stringValue] + nameTails.filter { !$0.isHidden }.map(\.stringValue)
    }

    /// The preview's lines as laid out, each with its frame (tests read them back).
    package var previewLineFrames: [(text: String, frame: NSRect)] {
        guard let previewLabels else { return [] }
        return [previewLabels.first, previewLabels.second].filter { !$0.isHidden && !$0.stringValue.isEmpty }.map { ($0.stringValue, $0.frame) }
    }

    /// The colour the name draws in (tests read it back).
    package var nameColor: NSColor? {
        name.textColor
    }

    /// The font the name draws in (tests read it back).
    package var nameFont: NSFont? {
        name.font
    }

    /// The count pill's digits and whether it leads with "@", nil without a pill (tests read it back).
    package var shownCount: (digits: String, at: Bool)? {
        guard let pill, !pill.isHidden else {
            return nil
        }
        return (pill.label.stringValue, !pill.at.isHidden)
    }

    /// The pills' corner radius at the row's density (tests read it back).
    package var pillRadius: CGFloat {
        Self.pillRadius(density)
    }

    /// The standard row's time as laid out (tests read it back).
    package var timeFrame: NSRect {
        previewLabels?.time.frame ?? .zero
    }

    /// The frame of the `bell.slash` at the trailing edge, nil on a row with alerts on (tests read it back).
    package var muteMarkFrame: NSRect? {
        muteMark.isHidden ? nil : muteMark.frame
    }

    /// Every part the row shows, by name, with its frame as laid out in the row's coordinates: the avatar or count tile,
    /// the glyph, the name, its suffix and mute mark, the time, the count pill or dot, the trailing glyphs and the preview
    /// lines; a hidden part or an empty label is left out (tests check that no two overlap and each lies in the row).
    package var shownParts: [(part: String, frame: NSRect)] {
        var parts: [(String, NSView)] = [("avatar", avatar), ("glyph", glyph), ("mute", muteMark)]
        if let countTile {
            parts.append(("countTile", countTile))
        }
        if let memberStack {
            parts.append(("memberStack", memberStack))
        }
        if let pill {
            parts.append(("pill", pill))
        }
        if let dot {
            parts.append(("dot", dot))
        }
        parts += [("name", name), ("suffix", suffix)]
        if let previewLabels {
            parts += [("time", previewLabels.time), ("preview", previewLabels.first), ("previewTail", previewLabels.second)]
        }
        parts += trailingViews.enumerated().map { ("trailing\($0.offset)", $0.element) }
        return parts.compactMap { part, view in
            if view.isHidden || view.frame.isEmpty {
                return nil
            }
            if let label = view as? NSTextField, label.stringValue.isEmpty {
                return nil
            }
            if let image = view as? NSImageView, image.image == nil {
                return nil
            }
            return (part, view.frame)
        }
    }

    /// The frames of the parts as laid out, in the row's coordinates (tests read them back).
    package var partFrames: RowPartFrames {
        RowPartFrames(
            glyph: glyph.isHidden ? nil : glyph.frame, avatar: avatar.isHidden ? nil : avatar.frame, name: name.frame, pill: pill?.isHidden == false ? pill?.frame : nil,
            trailing: trailingViews.filter { !$0.isHidden }.map(\.frame), selection: selectionRect)
    }

    /// Shows `item` at `density` and `listSize`, its avatar image from `avatars` (its monogram until the image is
    /// decoded) and, on a one-to-one direct conversation, its person's presence from `presence`; `time` is the standard
    /// row's formatted time.
    package func configure(
        _ item: RoomListItem, density: RoomListDensity, listSize: ListSize = .medium, locale: Locale, time: String = "", avatars: any RoomAvatarImages,
        presence: PresenceSource? = nil, invitationDecline: InvitationDeclineStatus? = nil, draft: Bool = false
    ) {
        invitationDeclineStatus = invitationDecline
        hasDraft = draft
        configurationCount &+= 1
        let previous = self.item
        if previous?.id != item.id || !draft { removeDraftButton() }
        let sourceChanged = photoSource !== avatars
        photoSource = avatars
        self.item = item
        self.locale = locale
        self.listSize = listSize
        timeText = time
        if density == .standard, previewLabels == nil {
            let labels = PreviewLabels()
            previewLabels = labels
            for label in labels.all { addSubview(label, positioned: .below, relativeTo: muteMark) }
        }
        let sideChanged = self.density != density || avatar.side != Self.avatarSide(density: density, listSize: listSize)
        self.density = density
        if sideChanged {
            resizeAvatar(to: Self.avatarSide(density: density, listSize: listSize))
        }
        // Slack's sidebar rows hang the mark past the avatar's trailing edge; its list with previews keeps the corner.
        avatar.presencePlacement = density == .compact ? .sidebarRow : .corner
        let leading = RowLeading(item)
        var glyphMade = false
        let stacked = Self.stacks(item, leading: leading, density: density)
        if stacked {
            let side = Self.avatarSide(density: density, listSize: listSize)
            let current = memberStack.map { !$0.isHidden && $0.frame.width == side } ?? false
            if !current || sourceChanged || previous?.id != item.id || previous?.stack != item.stack {
                memberStack?.first.releasePhoto()
                memberStack?.second.releasePhoto()
                memberStack?.removeFromSuperview()
                let stack = MemberStackView(
                    side: side, surface: .listPane, first: .defaultAvatar(userID: item.stack[0].user), second: .defaultAvatar(userID: item.stack[1].user))
                stack.frame.size = NSSize(width: side, height: side)
                stack.setAccessibilityElement(false)
                addSubview(stack)
                memberStack = stack
                stack.first.show(.defaultAvatar(userID: item.stack[0].user), photo: item.stack[0].photo, from: avatars)
                stack.second.show(.defaultAvatar(userID: item.stack[1].user), photo: item.stack[1].photo, from: avatars)
            }
            countTile?.isHidden = true
        } else {
            memberStack?.first.releasePhoto()
            memberStack?.second.releasePhoto()
            memberStack?.isHidden = true
        }
        if !stacked, case .countTile(let count) = leading {
            let side = Self.avatarSide(density: density, listSize: listSize)
            if countTile?.side != side {
                countTile?.removeFromSuperview()
                let tile = GroupGlyphView(count: count, side: side)
                addSubview(tile)
                countTile = tile
                glyphMade = true
            }
            countTile?.update(count: count)
            countTile?.isHidden = false
        } else {
            countTile?.isHidden = true
        }
        avatar.mark = leading == .serverNotices ? .badge(.seal) : .none
        showPresence(presence)
        if sourceChanged || sideChanged || glyphMade || previous?.id != item.id || previous?.avatar != item.avatar || previous?.title != item.title
            || previous?.directPeer != item.directPeer || previous?.groupLead != item.groupLead || previous?.personAvatar != item.personAvatar
            || previous?.face != item.face
        {
            releaseAvatar()
            let title = RoomListText.title(item.title, locale: locale)
            // A person's conversation shows its person, the same as in their messages and the header: their photo, or
            // their default avatar from their user ID until it arrives or when they have none, also after they left; the
            // neutral tile while the person is not known yet; a group its first member's (`ConversationFaces`). A room,
            // and a group with its own photo until the photo arrives, shows the room's monogram (C28 rules 3 and 4).
            let fallback = leading == .groupPhoto
                ? AvatarContent.roomMonogram(roomID: item.id.rawValue, name: title)
                : AvatarContent.conversation(face: item.face, roomID: item.id.rawValue, title: title)
            let photo = photo(of: item)
            avatar.show(fallback, photo: photo?.inGroupGlyph == false ? photo?.uri : nil, from: avatars)
            let lead = item.groupLead.map { AvatarContent.defaultAvatar(userID: $0) } ?? .personNotKnown
            countTile?.avatar.show(lead, photo: photo?.inGroupGlyph == true ? photo?.uri : nil, from: avatars)
        }
        restyle()
    }

    /// Replaces the leading view when the row's portrait size changes so it draws and clips at the measured size.
    private func resizeAvatar(to side: CGFloat) {
        avatar.removeFromSuperview()
        avatar = AvatarView(side: side, surface: .listPane)
        addSubview(avatar)
    }

    /// The photo the row shows, and whether it goes in the group glyph: a one-to-one direct conversation's person's
    /// photo (the room's own photo when the person has none), a group's own photo (C28 rule 3) or else its first
    /// member's in its glyph, the server notices room's, a space invitation's, and on standard rows a room's; nil for a
    /// compact room row, which keeps its glyph.
    private func photo(of item: RoomListItem) -> (uri: MxcUri, inGroupGlyph: Bool)? {
        let room: MxcUri? =
            if case .media(let uri) = item.avatar {
                uri
            } else {
                nil
            }
        switch RowLeading(item) {
        case .person: return (item.personAvatar ?? room).map { ($0, false) }
        case .countTile: return item.personAvatar.map { ($0, true) }
        case .groupPhoto, .serverNotices, .space: return room.map { ($0, false) }
        case .glyph: return density == .standard ? room.map { ($0, false) } : nil
        }
    }

    /// The avatar's side at a density and list size: C34's compact 20 pt (18 small, 24 large), the standard row's 36 pt.
    static func avatarSide(density: RoomListDensity, listSize: ListSize) -> CGFloat {
        switch density {
        case .compact: listSize.avatarSide
        case .standard: StandardRowGeometry.avatarSide
        }
    }

    /// Whether the row draws an avatar: a one-to-one direct conversation's, the server notices room's and a space
    /// invitation's at every density, and on standard rows a room's; a compact room row keeps its glyph even with a
    /// photo, and a direct conversation with two or more others shows its group glyph instead (3.4.4, C34).
    private func showsAvatar(of item: RoomListItem) -> Bool {
        switch RowLeading(item) {
        case .person, .groupPhoto, .serverNotices, .space: true
        case .glyph: density == .standard
        case .countTile: false
        }
    }

    /// Shows the person's presence on a one-to-one direct conversation's avatar, as Slack's DM rows; any other row
    /// keeps its mark.
    package func showPresence(_ presence: PresenceSource?) {
        guard let item, RowLeading(item) == .person else {
            return
        }
        avatar.mark = Self.presenceMark(presence).map(AvatarMark.presence) ?? .none
    }

    /// The presence mark of a direct conversation's row, as Slack's DM rows draw it (owner-02, sidebar/009, 036, 056):
    /// a person who is `online` fills; one who is `unavailable` or `offline` rings, as Slack rings everyone who is not
    /// active. A person whose presence never arrived (a server with presence off), an unknown state and every row a
    /// guest sees draw nothing: Fabric does not claim someone is away when it cannot know.
    static func presenceMark(_ source: PresenceSource?) -> PresenceMark? {
        guard let source else {
            return nil
        }
        if case .person(.offline?) = source {
            return .away
        }
        return PresenceMark(source)
    }

    /// What the row's leading slot shows (tests read it back): the glyph, an avatar, or the group glyph.
    package var leadingSlot: RowLeading? {
        item.map(RowLeading.init)
    }

    /// Whether `item`'s row draws the two-member stack: a standard row of a group conversation with two known members
    /// and no photo of its own; a compact row keeps the count tile (C-142).
    static func stacks(_ item: RoomListItem, leading: RowLeading, density: RoomListDensity) -> Bool {
        guard density == .standard, case .countTile = leading else {
            return false
        }
        return item.stack.count == 2
    }

    /// The row's two-member stack while it shows (tests read it back).
    package var shownMemberStack: MemberStackView? {
        memberStack.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The row's group glyph while it shows (tests read it back).
    package var groupGlyph: GroupGlyphView? {
        countTile.flatMap { $0.isHidden ? nil : $0 }
    }

    /// Whether the row shows its group glyph, and the number it holds (tests read it back).
    package var shownCountTile: Int? {
        countTile.flatMap { $0.isHidden ? nil : $0.count }
    }

    /// The mark drawn on the avatar's corner (tests read it back).
    package var avatarMark: AvatarMark {
        avatar.mark
    }

    /// The presence mark's frame in the avatar's coordinates (y up from its foot), nil where the side carries none
    /// (tests read it back).
    package var presenceFrame: CGRect? {
        avatar.presenceFrame
    }

    /// The presence mark's colour as drawn (tests read it back).
    package var presenceColour: CGColor? {
        avatar.presenceColour
    }

    /// The frame of the row's name label (tests read it back).
    package var nameFrame: NSRect {
        name.frame
    }

    /// Releases demand for both possible leading picture placements when the row is reused.
    private func releaseAvatar() {
        avatar.releasePhoto()
        countTile?.avatar.releasePhoto()
    }

    /// While the window holds the list's selected look (a conversation switch whose pane does not show the next
    /// conversation yet, DECISIONS "Motion" rule 4), whether this row looks selected; nil follows the table's selection.
    package var heldSelected: Bool? {
        didSet {
            guard heldSelected != oldValue else {
                return
            }
            restyle()
            needsDisplay = true
        }
    }

    /// AppKit reads isSelected before deciding whether to deselect a row. Hiding it there while a draft
    /// covers the conversation leaves the old row selected when the draft reveals a different room.
    package var showsSelection: Bool { heldSelected ?? isSelected }

    package override var isSelected: Bool {
        didSet {
            if heldSelected == nil, isSelected != oldValue {
                restyle()
            }
        }
    }

    /// The row draws its own selected plate and colours every part itself, so its parts keep the normal background
    /// style: with the emphasized style AppKit drew the join-rule glyph white on the light selected plate whenever the
    /// list had the keyboard, and the lock vanished.
    package override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    /// Redraws selection when the table's emphasis changes.
    package override var isEmphasized: Bool {
        didSet {
            needsDisplay = true
        }
    }

    /// Applies the texts, fonts and colours of the item in the row's state, then lays out.
    private func restyle() {
        toolTip = nil
        guard let item else {
            return
        }
        let row = markRow
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        // The colours follow `ink`: the row's own state, or a plain row's on Slack's dark list with previews.
        let ink = inkRow(in: appearance)
        let title = RoomListText.title(item.title, locale: locale)
        roomTitle = title
        let weight = nameWeight
        let read = readRole(in: appearance)
        // Slack's list with previews names every conversation in Bold, an unread one in Black (sidebar/009).
        name.font = FabricFont.font(density == .standard && weight.role != .listRowUnread ? .listSection : weight.role, list: listSize)
        name.stringValue = title
        name.textColor = sidebarPalette.color(Self.nameRole(weight: weight, row: ink, read: read), in: appearance)
        let meta = sidebarPalette.color(ink == .unselected ? .listMeta : Self.selectedTextRole(ink), in: appearance)
        // Show the actual sender on a separate line even in compact invitations.
        let inviter = density == .compact ? RoomListText.inviterSuffix(of: item) : nil
        // Two groups can share their first person. Keep both ends of a one-line list of names.
        let listsPeople = density == .compact && (item.otherMembers ?? 0) > 1
        name.lineBreakMode = inviter != nil || listsPeople ? .byTruncatingMiddle : .byTruncatingTail
        suffix.stringValue = inviter ?? RoomListText.suffix(of: item) ?? ""
        suffix.lineBreakMode = item.addressLabel == nil ? .byTruncatingTail : .byTruncatingMiddle
        suffix.isHidden = suffix.stringValue.isEmpty
        suffix.font = FabricFont.font(.listRowSuffix, list: listSize)
        suffix.textColor = meta
        if density == .standard, item.ownConversation {
            suffix.font = FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
            suffix.textColor = name.textColor
        }
        if density == .standard, let labels = previewLabels {
            labels.time.stringValue = timeText
            labels.time.isHidden = timeText.isEmpty
            // An unread conversation's time follows the weight of the name and keeps the preview list's ink.
            let unreadTime = weight == .unread && row == .unselected
            labels.time.font = FabricFont.font(size: StandardRowGeometry.timeSize, weight: unreadTime ? .bold : .regular, design: .standard)
            labels.time.textColor = unreadTime && !drawsDarkPreviewList(in: appearance) ? sidebarPalette.color(.listTextUnread, in: appearance) : meta
            previewText = RoomListText.preview(item.preview)
            labels.first.isHidden = previewText.isEmpty
            labels.second.isHidden = true
            let previewInk: ThemeColourRole = drawsDarkPreviewList(in: appearance) && weight != .unread ? .listText : read
            for line in [labels.first, labels.second] {
                line.font = FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
                line.textColor = sidebarPalette.color(ink == .unselected ? previewInk : Self.selectedTextRole(ink), in: appearance)
            }
        } else {
            previewText = ""
            previewLabels?.all.forEach { $0.isHidden = true }
        }
        muteMark.isHidden = item.alerts != .hidden
        if !muteMark.isHidden {
            muteMark.image = FabricSymbol.image(SymbolUse(.bellSlash, listSize.trailingGlyph - SidebarRowMetrics.mutedGlyphReduction))
            muteMark.contentTintColor = sidebarPalette.color(ink == .unselected ? .listText : Self.selectedTextRole(ink), in: appearance)
        }
        let avatarShown = showsAvatar(of: item)
        let tileShown = (countTile.map { !$0.isHidden } ?? false) || (memberStack.map { !$0.isHidden } ?? false)
        glyph.isHidden = avatarShown || tileShown
        if !glyph.isHidden {
            glyph.image = FabricSymbol.image(SymbolUse(item.access.sidebarSymbol, listSize.roomGlyph, .regular))
            glyph.contentTintColor = name.textColor
        }
        avatar.isHidden = !avatarShown
        avatar.sidebarPalette = sidebarPalette
        avatar.surface = GroupGlyphView.surface(on: ink)
        countTile?.sidebarPalette = sidebarPalette
        countTile?.row = ink
        // The open Home conversation shows its draft in its composer; its row draws no pencil (C-241).
        // Slack's DMs page keeps the open conversation's pencil after its time.
        trailing = TrailingMark.marks(of: item, invitationDecline: invitationDeclineStatus, draft: hasDraft && (row == .unselected || density == .standard))
        // The glyph is remade after a selection. Recreate its target above it too.
        if !trailing.contains(.draft) { removeDraftButton() }
        while trailingViews.count > trailing.count {
            trailingViews.removeLast().removeFromSuperview()
        }
        while trailingViews.count < trailing.count {
            let view = DecorativeImageView()
            trailingViews.append(view)
            addSubview(view)
        }
        let side = listSize.trailingGlyph
        for (view, mark) in zip(trailingViews, trailing) {
            view.isHidden = false
            // Slack's DMs page draws its pencil on its own square, larger than the sidebar's.
            view.image = mark == .draft
                ? (density == .standard ? IconOutline.draftPencil.image(side: StandardRowGeometry.draftSide) : Self.draftMark(side: side))
                : FabricSymbol.image(SymbolUse(mark.symbol, side))
            view.contentTintColor = sidebarPalette.color(Self.markRole(mark, row: ink), in: appearance)
        }
        let style: CountPillStyle
        if case .highlight = item.badge {
            style = .highlight
        } else {
            style = .list(row)
        }
        // A highlight can still be unread in a thread while the main conversation is open.
        let mark = row == .unselected || style == .highlight ? Self.countMark(of: item) : .none
        if mark != .none, pill?.style != style || pill?.listSize != listSize || pill?.sidebarPalette != sidebarPalette {
            pill?.removeFromSuperview()
            let made = CountPillView(style: style, count: 0, listSize: listSize, sidebarPalette: sidebarPalette)
            addSubview(made)
            pill = made
        }
        pill?.locale = locale
        pill?.show(mark)
        let dotKind = Self.dot(of: item).map { DotKind.list($0, on: ink) }
        if dot?.kind != dotKind || dot?.sidebarPalette != sidebarPalette {
            dot?.removeFromSuperview()
            dot = dotKind.map { UnreadDotView(kind: $0, sidebarPalette: sidebarPalette) }
            dot.map(addSubview)
        }
        // C34: a muted or held row dims everything but its count pill, and draws at full opacity while selected; the
        // row view itself stays opaque, so the selection and hover pills keep their colours.
        let dimmed = Self.muted(item) && row == .unselected ? CGFloat(FabricTheme.current.listMuted.value(in: appearance)) : 1
        previewLabels?.all.forEach { $0.alphaValue = dimmed }
        for view in [glyph, avatar, name, suffix, muteMark] as [NSView] + trailingViews + [dot, countTile].compactMap({ $0 }) {
            view.alphaValue = dimmed
        }
        pill?.alphaValue = 1
        // The trailing glyphs were added again over the row: the actions bar goes back over them.
        showActions()
        needsLayout = true
        needsDisplay = true
    }

    /// The count a row shows (C29), always as plain digits, as Slack's sidebar badges are (owner-01, owner-02,
    /// sidebar/008, 009, 041, 042 never show "@"): its highlight count; a direct conversation's notification count; a
    /// room's ordinary unread messages show no count, only its unread name, as in Slack's sidebar, where a badge means
    /// someone is waiting for you (C-420). A row with alerts hidden shows only a highlight count, a held row none.
    package static func countMark(of item: RoomListItem) -> CountMark {
        guard item.standing == .member else {
            return .none
        }
        switch CountMark(item.badge) {
        case .none: return .none
        case .count(let count): return item.alerts == .hidden || item.directness != .direct ? .none : .count(count)
        case .mention(let count): return .count(count)
        }
    }

    /// Whether a row draws at `listMuted`: alerts hidden, or a held row (3.4.4).
    static func muted(_ item: RoomListItem) -> Bool {
        if case .held = item.standing {
            return true
        }
        return item.alerts == .hidden
    }

    /// The trailing dot of a row without a count: an invitation's 8 pt dot; never on a held or knocked row (3.4.4). A
    /// muted unread room shows no dot: Slack marks a muted channel by its dimmed name and the `bell.slash` after it alone.
    static func dot(of item: RoomListItem) -> ListDot? {
        guard item.standing == .member else {
            return nil
        }
        return item.section == .invites ? .invitation : nil
    }

    /// The name's colour role, `read` for a read conversation's.
    static func nameRole(weight: RowNameWeight, row: MarkRow, read: ThemeColourRole = .listText) -> ThemeColourRole {
        switch row {
        case .unselected: weight == .unread ? .listTextUnread : read
        case .selected, .selectedInactive: selectedTextRole(row)
        }
    }

    /// On the dark inbox the open conversation keeps its colours. A subtler wash follows the pointer.
    private func drawsDarkPreviewList(in appearance: DesignAppearance) -> Bool {
        density == .standard && !findResult && appearance.isDark && !appearance.isHighContrast
    }

    /// The state the row's colours follow: its own, or a plain row's on Slack's dark list with previews.
    private func inkRow(in appearance: DesignAppearance) -> MarkRow {
        drawsDarkPreviewList(in: appearance) ? .unselected : markRow
    }

    /// The colour role of a read conversation's name: `listText`, or the primary ink, `listTextUnread`, on
    /// Slack's dark list with previews.
    private func readRole(in appearance: DesignAppearance) -> ThemeColourRole {
        drawsDarkPreviewList(in: appearance) ? .listTextUnread : .listText
    }

    /// A trailing mark's colour role: its own on an unselected row; on a selected row the selected text's, except a
    /// failure, which keeps the failure colour the theme gives the selected pill, so it never reads as an ordinary
    /// badge (C-400).
    package static func markRole(_ mark: TrailingMark, row: MarkRow) -> ThemeColourRole {
        switch (mark, row) {
        case (_, .unselected): mark.role
        case (.notDelivered, .selected), (.notDelivered, .selectedInactive): .listFailureOnSelected
        default: selectedTextRole(row)
        }
    }

    static func selectedTextRole(_ row: MarkRow) -> ThemeColourRole {
        row == .selectedInactive ? .listSelectedInactiveText : .listSelectedText
    }

    /// The pill the selection and hover draw in: on a compact row inset 8 pt from both sides of the pane over the row's
    /// full height, as Slack's sidebar (C34, `listPill`: 0 to 28 pt); on a standard row the whole row, as Slack's list
    /// with previews.
    package var selectionRect: NSRect {
        conversationPlate.fillRect
    }

    /// The hairline at a standard row's foot, across the whole row, as between the rows of Slack's list with previews
    /// (nil on a compact row; tests read it back).
    package var separatorRect: NSRect? {
        conversationPlate.separatorRect
    }

    /// Home and DMs use the kit's measured conversation plates.
    private var conversationPlate: SidebarRowPlate {
        SidebarRowPlate(density == .compact ? .compactConversation : .directMessage, in: bounds, metrics: SidebarRowMetrics.plate)
    }

    /// Draws the row, then a standard row's hairline over its fills, then the keyboard focus ring.
    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // AppKit calls drawSelection only for the actual table selection. Keep the old plate up
        // until the conversation swap, even if the table has already selected its destination.
        if !isSelected, showsSelection {
            drawSelection(in: dirtyRect)
        }
        let plate = conversationPlate
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        if plate.separatorRect != nil {
            let rule: ThemeColourRole = sidebarPalette == .workspace ? .listTile : .listRule
            plate.drawSeparator(sidebarPalette.color(rule, in: appearance))
        }
        if keyboardFocused {
            plate.drawFocus(sidebarPalette.color(inkRow(in: appearance) == .unselected ? .listFocusRing : .listSelectedText, in: appearance))
        }
    }

    /// The line the keyboard focus ring is stroked along while the row holds the keyboard cursor: 2 pt wide, its outer
    /// edge 2 pt inside the pill, radius 6 (C34, 3.32.5); nil otherwise (tests read it back).
    package var focusRingRect: NSRect? {
        keyboardFocused ? conversationPlate.focusRect : nil
    }

    /// Conversation rows use the list theme's selected pill, or its faint hover on Slack's dark list with previews.
    package override func drawSelection(in dirtyRect: NSRect) {
        guard showsSelection else {
            return
        }
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        let fill: ThemeColourRole = drawsDarkPreviewList(in: appearance) ? .listHover : windowKey == .key ? .listSelected : .listSelectedInactive
        conversationPlate.drawFill(sidebarPalette.color(fill, in: appearance))
    }

    /// The hover wash ties the actions to their row without looking like a second selection.
    package override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !showsSelection else { return }
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        let hover = sidebarPalette.color(.listHover, in: appearance)
        conversationPlate.drawFill(drawsDarkPreviewList(in: appearance) ? hover.withAlphaComponent(hover.alphaComponent * 0.45) : hover)
    }

    /// No separators between rows.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// The width of a space in `font`, which parts the name from the own conversation's "(you)" as in Slack's text.
    static func spaceWidth(of font: NSFont?) -> CGFloat {
        guard let font else { return 0 }
        return (" " as NSString).size(withAttributes: [.font: font]).width
    }

    /// The pills' radius: 2.4's `listPillRadius` (6) on compact rows; square on standard rows, whose fills span the row
    /// as Slack's list with previews (C34).
    static func pillRadius(_ density: RoomListDensity) -> CGFloat {
        switch density {
        case .compact: SidebarRowMetrics.compactPlateRadius
        case .standard: 0
        }
    }

    /// Re-resolves colours in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The parts the current layout pass framed, left to right until the pass ends.
    private var placed: [NSView] = []

    /// Frames `view` at `rect`, measured from the row's left edge until the pass mirrors it.
    private func place(_ view: NSView, _ rect: NSRect) {
        view.frame = rect
        placed.append(view)
    }

    /// The direction changed: the parts take the mirrored places.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsLayout = true
        }
    }

    /// Frames the parts (3.4.4's geometry) from the leading edge: computed left to right, then, in a right-to-left
    /// language, mirrored across the row, so the glyph column and the name start at the right and the trailing slot ends
    /// at the left (DESIGN.md 3.0). The selection and hover pills are symmetric and stay.
    package override func layout() {
        super.layout()
        placed = []
        if item != nil {
            switch density {
            case .compact: layoutCompact()
            case .standard:
                layoutStandard()
            }
        }
        if density != .standard || item == nil {
            nameTails.forEach { $0.isHidden = true }
        }
        layoutSwipe()
        LayoutMirror(self).apply(to: placed)
        placed = []
        layoutDraftButton()
    }

    /// The mark already follows the heading, badges, theme and reading direction.
    /// Give it a press area without taking any more room from the name.
    private func layoutDraftButton() {
        guard resumeDraft != nil, !findResult, swipeActionsView == nil,
              let index = trailing.firstIndex(of: .draft), !trailingViews[index].isHidden,
              !trailingViews[index].frame.isEmpty else {
            draftButton?.isHidden = true
            return
        }
        let mark = trailingViews[index]
        let button: IconButton
        if let draftButton {
            button = draftButton
        } else {
            button = IconButton(image: nil, label: L10n.newMessageResumeDraft())
            button.identifier = Self.actionsIdentifier
            button.target = self
            button.action = #selector(resumeClicked(_:))
            addSubview(button)
            draftButton = button
        }
        let spoken = [L10n.newMessageResumeDraft(), roomTitle, item?.addressLabel?.full].compactMap { $0 }.joined(separator: ", ")
        if button.accessibilityLabel() != spoken { button.setVoiceOverLabel(spoken) }
        let ink = mark.contentTintColor ?? .labelColor
        button.colours = IconButtonColours(ink: ink, hover: ink.withAlphaComponent(0.14), pressed: ink.withAlphaComponent(0.24))
        let side = min(26, bounds.height)
        button.frame = CGRect(x: mark.frame.midX - side / 2, y: mark.frame.midY - side / 2, width: side, height: side).intersection(bounds)
        button.isHidden = false
    }

    @objc private func resumeClicked(_ sender: NSButton) {
        guard sender === draftButton, !sender.isHiddenOrHasHiddenAncestor, hasDraft, let item, item.standing == .member else { return }
        resumeDraft?(item.id)
    }

    private func removeDraftButton() {
        draftButton?.removeFromSuperview()
        draftButton = nil
    }

    /// Prefer the whole handle. If there is not enough room, keep the part
    /// that differs from the next contact instead of a shared prefix.
    private func fitHandle(to width: CGFloat) {
        guard let handle = item?.addressLabel, handle.text != handle.compact, let font = suffix.font else { return }
        let full = (handle.text as NSString).size(withAttributes: [.font: font]).width + SidebarRowMetrics.labelHorizontalInsets
        let text = full <= width ? handle.text : handle.compact
        if text != suffix.stringValue {
            suffix.stringValue = text
            suffix.sizeToFit()
        }
    }

    /// The compact row: the glyph column from x 32, 16 pt wide (from x 24 in a narrow pane, `narrowShift`); the name 8 pt
    /// after it; the trailing slot ending 16 pt from the trailing edge, glyphs 4 pt apart, the count last.
    private func layoutCompact() {
        let invitation = item.flatMap(RoomListText.inviterSuffix)
        suffix.sizeToFit()
        // Keep the room glyph and unread mark beside the title, leaving
        // the whole second line available for the inviter's Matrix ID.
        let height = max(0, bounds.height - (invitation == nil ? 0 : suffix.frame.height))
        let columnStart = FabricMetric.listGlyphLeading - Self.narrowShift(rowWidth: bounds.width)
        let columnWidth = FabricMetric.listGlyphWidth
        let side = avatar.side
        place(avatar, NSRect(x: columnStart + (columnWidth - side) / 2, y: ((height - side) / 2).rounded(), width: side, height: side))
        if let countTile {
            let tileSide = countTile.frame.width
            place(countTile, NSRect(x: columnStart + (columnWidth - tileSide) / 2, y: ((height - tileSide) / 2).rounded(), width: tileSide, height: tileSide))
        }
        if let image = glyph.image {
            let size = image.size
            place(glyph, NSRect(x: columnStart + (columnWidth - size.width) / 2, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height))
        }
        let nameX = Self.compactNameX(rowWidth: bounds.width)
        let trailingEnd = layoutTrailing(centreY: height / 2, nameStart: nameX)
        name.sizeToFit()
        let lineHeight = name.frame.height
        let suffixGap = FabricMetric.listSuffixGap
        let available = max(trailingEnd - 8 - nameX, 0)
        if let item, let inviter = invitation {
            layoutInvitation(item, inviter: inviter, x: nameX, available: available)
            return
        }
        let padding = SidebarRowMetrics.labelHorizontalInsets
        let attributes: [NSAttributedString.Key: Any] = [.font: name.font ?? FabricFont.font(.listRow, list: listSize)]
        let naturalName = ceil((roomTitle as NSString).size(withAttributes: attributes).width) + padding
        // Keep a room's familiar name beside the distinguishing part of
        // its alias. A fragment like “#…fr” means little on its own.
        let alias = item?.addressLabel?.full.first == "#"
        fitHandle(to: alias ? available - naturalName - suffixGap : available)
        let suffixWidth = suffix.stringValue.isEmpty ? 0 : suffix.frame.width + suffixGap
        // At the narrowest widths, two ellipses can leave both contacts
        // looking identical. Give the handle the whole line in that case.
        if let handle = item?.addressLabel, handle.full.first != "!", naturalName + suffixWidth > available,
            !alias || available - suffixWidth < 3 * (name.font?.pointSize ?? 15) {
            let full = ceil((handle.text as NSString).size(withAttributes: attributes).width) + padding
            name.stringValue = full <= available ? handle.text : handle.compact
            name.lineBreakMode = .byTruncatingTail
            suffix.isHidden = true
            toolTip = RoomListText.helpTag(peer: item?.directPeer, truncated: roomTitle)
            place(name, NSRect(x: nameX, y: ((height - lineHeight) / 2).rounded(), width: available, height: lineHeight))
            return
        }
        // Slack cuts the self-DM's name and "(you)" as one label when both don't fit.
        let dropsYou = item?.ownConversation == true && naturalName + suffixWidth > available
        let nameWidth = dropsYou ? available : min(naturalName, max(available - suffixWidth, 0))
        var shownName = dropsYou ? roomTitle + " " + suffix.stringValue : roomTitle
        if nameWidth < naturalName, let tail = item?.titleTail {
            shownName = ConversationTitle(name: roomTitle, address: nil, tail: tail).fitted {
                ceil(($0 as NSString).size(withAttributes: attributes).width) + padding <= nameWidth
            } ?? tail
            name.lineBreakMode = .byTruncatingMiddle
        }
        if name.stringValue != shownName {
            name.stringValue = shownName
        }
        suffix.isHidden = suffix.stringValue.isEmpty || dropsYou
        let truncated = dropsYou || nameWidth < naturalName
        toolTip = RoomListText.helpTag(peer: item?.directPeer, truncated: truncated ? roomTitle : nil)
        if alias, let handle = item?.addressLabel, truncated || suffix.stringValue != handle.text {
            toolTip = roomTitle + "\n" + handle.full
        }
        place(name, NSRect(x: nameX, y: ((height - lineHeight) / 2).rounded(), width: nameWidth, height: lineHeight))
        let suffixY = name.frame.minY + (lineHeight - suffix.frame.height) / 2 + SidebarRowMetrics.suffixBaselineAdjustment
        place(suffix, NSRect(x: name.frame.maxX + suffixGap, y: suffixY, width: suffix.frame.width, height: suffix.frame.height))
    }

    /// Invitations need both the room and the account that sent them, including in the compact list.
    package static func invitationHeight(_ size: ListSize) -> CGFloat {
        size.rowPitch + size.value(small: 14, medium: 16, large: 18)
    }

    private func layoutInvitation(_ item: RoomListItem, inviter: String, x: CGFloat, available: CGFloat) {
        let title = ConversationTitle(name: roomTitle, address: item.compactInviter == nil ? item.addressLabel : nil)
        if let address = title.address, let font = name.font {
            name.stringValue = title.fitted { text in
                ceil((text as NSString).size(withAttributes: [.font: font]).width) + SidebarRowMetrics.labelHorizontalInsets <= available
            } ?? address.compact
        } else {
            name.stringValue = roomTitle
        }
        let idWidth = max(0, bounds.width - x - FabricMetric.listTrailingInset)
        if let compact = item.compactInviter, let font = suffix.font {
            let natural = ceil((inviter as NSString).size(withAttributes: [.font: font]).width) + SidebarRowMetrics.labelHorizontalInsets
            suffix.stringValue = natural > idWidth ? compact : inviter
        }
        suffix.isHidden = false
        suffix.lineBreakMode = .byTruncatingMiddle
        let top = ((bounds.height - name.frame.height - suffix.frame.height) / 2).rounded()
        place(name, CGRect(x: x, y: top, width: available, height: name.frame.height))
        place(suffix, CGRect(x: x, y: name.frame.maxY, width: idWidth, height: suffix.frame.height))
        toolTip = [roomTitle, inviter, item.addressLabel?.full].compactMap { $0 }.joined(separator: "\n")
    }

    /// The compact row's name label in a row `rowWidth` wide: its text 8 pt after the glyph column (x 56 inside the
    /// pane's rim, Slack's, or 48 in a narrow pane), the label's cell padding before it.
    static func compactNameX(rowWidth: CGFloat) -> CGFloat {
        FabricMetric.listGlyphTrailing + 8 - SidebarRowMetrics.labelPadding - narrowShift(rowWidth: rowWidth)
    }

    /// How far a compact row's glyph and name move toward the leading edge in a row `rowWidth` wide: none in a pane
    /// 219 pt or wider between its rims, else 8 pt, as Slack's narrow sidebar pads its rows 16 px instead of 24
    /// (`listNarrowRows`).
    static func narrowShift(rowWidth: CGFloat) -> CGFloat {
        rowWidth < 219 ? 8 : 0
    }

    /// Standard rows share the name line between the title, status and time or actions. The preview has
    /// up to two full lines beneath it. The list measures both before it knows the trailing marks.
    private func layoutStandard() {
        guard let labels = previewLabels else { return }
        let time = labels.time, preview = labels.first, previewTail = labels.second
        let side = avatar.side
        let leading = StandardRowGeometry.leading
        place(avatar, NSRect(x: leading, y: StandardRowGeometry.avatarTop, width: side, height: side))
        if let countTile {
            place(countTile, NSRect(x: leading, y: StandardRowGeometry.avatarTop, width: side, height: side))
        }
        if let memberStack, !memberStack.isHidden {
            place(memberStack, NSRect(x: leading, y: StandardRowGeometry.avatarTop, width: side, height: side))
        }
        let textX = StandardRowGeometry.textX
        let labelX = textX - SidebarRowMetrics.labelPadding
        let trailingInset = FabricMetric.listTrailingInset
        let edge = bounds.width - trailingInset
        name.stringValue = roomTitle
        name.sizeToFit()
        suffix.sizeToFit()
        time.sizeToFit()
        let prior: [UserText]
        let flat: String
        if case .exchange(let earlier, let latest) = item?.preview {
            prior = earlier
            flat = latest.revealForDisplay()
        } else {
            prior = []
            flat = previewText.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        let lineHeight = name.frame.height
        let nameCentre = flat.isEmpty ? StandardRowGeometry.avatarTop + side / 2 : StandardRowGeometry.nameCentre
        let nameTop = (nameCentre - lineHeight / 2).rounded()
        let slotStart = layoutTrailing(centreY: nameCentre, nameStart: labelX)
        // Slack's DMs pencil sits on the time's line box, not centred on the name.
        for (index, view) in trailingViews.enumerated() where trailing.indices.contains(index) && trailing[index] == .draft && !view.isHidden {
            view.frame.origin.y = nameTop
        }
        let timeEnd = slotStart < edge ? slotStart + SidebarRowMetrics.labelPadding : edge + SidebarRowMetrics.labelPadding
        fitHandle(to: edge + SidebarRowMetrics.labelPadding - labelX)
        let suffixExtent = suffix.isHidden ? 0 : suffix.frame.width + FabricMetric.listSuffixGap
        let stacksHandle = item?.addressLabel != nil
            && name.frame.width + suffixExtent + time.frame.width + StandardRowGeometry.nameTimeGap > timeEnd - labelX
        let suffixWidth = stacksHandle ? 0 : suffixExtent
        // Keep the count and glyphs fixed. Move a DM's date to the preview if the name needs more than two lines.
        let nameWithTime = timeEnd - time.frame.width - 6 - labelX - suffixWidth
        let keepsDate = item?.directMessageDate != nil
        let squeezesName = nameWithTime < min(name.frame.width, SidebarRowMetrics.standardNameFloor)
        let dateNameWidth = timeEnd - time.frame.width - StandardRowGeometry.nameTimeGap - labelX - suffixWidth
        time.isHidden = time.stringValue.isEmpty || (!keepsDate && squeezesName)
        let dateOnPreview = keepsDate && !time.isHidden && (stacksHandle ? name.frame.width > dateNameWidth :
            name.font.map { StandardRowName.needsMoreRoom(roomTitle, font: $0, width: dateNameWidth) } == true)
        let dateEnd = dateOnPreview ? edge + SidebarRowMetrics.labelPadding : timeEnd
        let dateWidth = min(time.frame.width, max(dateEnd - labelX, 0))
        let previewCentre = StandardRowGeometry.previewTop + StandardRowGeometry.previewLineHeight / 2
        let dateY = dateOnPreview ? (previewCentre - time.frame.height / 2).rounded() : nameTop
        place(time, NSRect(x: dateEnd - dateWidth, y: dateY, width: dateWidth, height: time.frame.height))
        // Slack's preview ends short of a date that moved onto it.
        var firstLineEnd = edge + SidebarRowMetrics.labelPadding
        if dateOnPreview {
            firstLineEnd = time.frame.minX - 6 + 2 * SidebarRowMetrics.labelPadding
        }
        let insets = SidebarRowMetrics.labelHorizontalInsets
        let nameEnd = time.isHidden || dateOnPreview ? timeEnd : time.frame.minX + 2 * SidebarRowMetrics.labelPadding - StandardRowGeometry.nameTimeGap
        let wrapWidth = max(nameEnd - labelX - insets - suffixWidth, 0)
        // The row's height holds the name's lines and the preview's: the name takes what it needs, the preview keeps one.
        let pitch = StandardRowGeometry.previewLineHeight
        let slots = flat.isEmpty
            ? Int(((bounds.height - StandardRowGeometry.height(previewLines: 0)) / pitch).rounded()) + 1
            : Int(((bounds.height - StandardRowGeometry.previewTop - StandardRowGeometry.bottom) / pitch).rounded()) + 1
        let wrapped = name.font.map { PreviewLines.wrap(roomTitle, font: $0, width: wrapWidth) } ?? [roomTitle]
        let preferredNameLines = stacksHandle ? 2 : min(max(wrapped.count, 1), 2)
        let nameLineCount = min(preferredNameLines, max(slots - (flat.isEmpty ? 0 : 1), 1))
        let fullWidth = max(edge + SidebarRowMetrics.labelPadding - labelX, 0)
        let firstWidth = max(min(fullWidth, firstLineEnd - labelX), 0)
        let previewFont = preview.font ?? FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
        let ownPreviewLines = !prior.isEmpty ? 2 : PreviewLines.count(flat, font: previewFont, width: firstWidth - insets)
        if preferredNameLines + ownPreviewLines != slots, let onNameLines {
            let lines = preferredNameLines
            let rowWidth = bounds.width
            let room = item?.id
            let title = roomTitle
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.item?.id == room, self.roomTitle == title, self.bounds.width == rowWidth else { return }
                    onNameLines(lines, rowWidth)
                }
            }
        }
        let nameLines = nameLineCount > 1 && !stacksHandle ? Array(wrapped.prefix(nameLineCount - 1)) + [wrapped.dropFirst(nameLineCount - 1).joined(separator: " ")] : [roomTitle]
        if nameLineCount > 1 {
            name.stringValue = nameLines[0]
            name.sizeToFit()
        }
        let nameWidth = min(name.frame.width, max(nameEnd - labelX - suffixWidth, 0))
        let truncated = nameLineCount > 1 ? wrapped.count > nameLineCount : nameWidth < name.frame.width
        toolTip = RoomListText.helpTag(peer: item?.directPeer, truncated: truncated ? roomTitle : nil)
        place(name, NSRect(x: labelX, y: nameTop, width: nameWidth, height: lineHeight))
        let lastName = layoutNameTails(nameLines.dropFirst(), x: labelX, top: nameTop, width: max(nameEnd - labelX - suffixWidth, 0), lineHeight: lineHeight)
        let ownSuffix = item?.ownConversation == true
        let suffixY = ownSuffix ? lastName.minY : lastName.maxY - suffix.frame.height - SidebarRowMetrics.suffixBaselineAdjustment
        let suffixGap = ownSuffix ? Self.spaceWidth(of: name.font) - 2 * SidebarRowMetrics.labelPadding : FabricMetric.listSuffixGap
        let shift = CGFloat(nameLineCount - 1) * StandardRowGeometry.nameLineHeight
        if stacksHandle {
            place(suffix, NSRect(x: labelX, y: suffixY + shift, width: shift > 0 ? min(fullWidth, suffix.frame.width) : 0, height: suffix.frame.height))
        } else {
            place(suffix, NSRect(origin: NSPoint(x: lastName.maxX + suffixGap, y: suffixY), size: suffix.frame.size))
        }
        if dateOnPreview { time.frame.origin.y += shift }
        // Reserve the bar only after measuring the resting row. Hover must never change a row height,
        // a name break or a baseline, including when the menu holds the bar after the pointer leaves.
        let previewY = StandardRowGeometry.previewTop + shift + ((pitch - lineHeight) / 2)
        let first = NSRect(x: labelX, y: previewY, width: firstWidth, height: lineHeight)
        let previewLineCount = min(2, max(slots - nameLineCount, 1))
        // The actions replace the time on the name line. Put status marks before that slot
        // at rest too, so the count stays put and no message has to move or truncate.
        var box = RowActionsBarMetrics.box(buttons: readAction == nil ? 1 : 2, inRow: bounds)
        box.size.height = RowActionsBarMetrics.button
        box.origin.y = nameCentre - box.height / 2
        if !flat.isEmpty { box.origin.y = min(box.minY, (previewY - box.height).rounded(.down)) }
        let marks: [NSView?] = [pill, dot, muteMark]
        let status = marks.compactMap { $0 } + trailingViews
        if onMore != nil && slotStart < edge {
            let room = max(edge - box.minX, time.frame.width) + 6
            let end = max(name.frame.maxX, suffix.isHidden || stacksHandle ? 0 : suffix.frame.maxX)
            if !dateOnPreview && end + 6 <= slotStart - room {
                for mark in status where !mark.isHidden { mark.frame.origin.x -= room }
                time.frame.origin.x += edge - slotStart
            } else {
                box.origin.x -= min(edge - slotStart + 8, max(0, box.minX - labelX - 36))
            }
        }
        if let actionsBar, !actionsBar.isHidden {
            let clear = box.insetBy(dx: -6, dy: 0)
            if time.frame.intersects(clear) { time.isHidden = true }
            for label in [name] + nameTails where label.frame.intersects(clear) {
                label.frame.size.width = max(0, clear.minX - label.frame.minX)
            }
            // The trailing slots are measured afresh on each pass. Avoid leaving half a pill or glyph
            // beside the button without affecting the name's available width on the next pass.
            for mark in [suffix] + status where mark.frame.intersects(clear) {
                mark.frame = .zero
            }
            place(actionsBar, RowActionsBarMetrics.frame(around: box))
        }
        let lines: (first: String, second: String?)
        // Give the latest message the full width. A long update can still
        // use both lines, even while its conversation's actions are showing.
        if let previous = prior.last?.revealForDisplay(), previewLineCount > 1, PreviewLines.extent(flat, font: previewFont) <= fullWidth - insets {
            // Never skip the middle of an exchange. It may be a correction.
            let recent = previous + "  ·  " + flat
            if prior.count == 2, PreviewLines.extent(recent, font: previewFont) <= fullWidth - insets {
                lines = (prior[0].revealForDisplay(), recent)
            } else {
                lines = (previous, flat)
            }
            preview.lineBreakMode = .byTruncatingTail
        } else {
            lines = previewLineCount > 1 ? PreviewLines.preview(flat, font: previewFont, width: first.width - insets) : (flat, nil)
            preview.lineBreakMode = lines.second == nil ? .byTruncatingTail : .byClipping
        }
        preview.stringValue = lines.first
        previewTail.stringValue = lines.second ?? ""
        preview.isHidden = lines.first.isEmpty
        previewTail.isHidden = lines.second == nil
        place(preview, first)
        place(previewTail, NSRect(x: labelX, y: previewY + pitch, width: fullWidth, height: lineHeight))
    }

    /// Lays a wrapped name's further `lines` out under its first, `width` wide at most; returns the last line's frame.
    private func layoutNameTails(_ lines: ArraySlice<String>, x: CGFloat, top: CGFloat, width: CGFloat, lineHeight: CGFloat) -> NSRect {
        while nameTails.count < lines.count {
            let label = RowLabel()
            addSubview(label)
            nameTails.append(label)
        }
        var last = name.frame
        for (index, label) in nameTails.enumerated() {
            guard lines.indices.contains(lines.startIndex + index) else {
                label.isHidden = true
                continue
            }
            label.isHidden = false
            label.font = name.font
            label.textColor = name.textColor
            label.alphaValue = name.alphaValue
            label.stringValue = lines[lines.startIndex + index]
            label.sizeToFit()
            let y = top + CGFloat(index + 1) * StandardRowGeometry.nameLineHeight
            place(label, NSRect(x: x, y: y, width: min(label.frame.width, width), height: lineHeight))
            last = label.frame
        }
        return last
    }

    /// Lays the trailing slot out from the trailing inset leftwards around `centreY` (the count last, the glyphs before
    /// it in slot order, 4 pt apart; not delivered and degraded never drop); returns the slot's leading edge.
    private func layoutTrailing(centreY: CGFloat, nameStart: CGFloat) -> CGFloat {
        var x = bounds.width - FabricMetric.listTrailingInset
        if !muteMark.isHidden, let image = muteMark.image {
            place(muteMark, NSRect(x: x - image.size.width, y: (centreY - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height))
            x = muteMark.frame.minX - FabricMetric.listTrailingGap
        }
        if let pill, !pill.isHidden {
            let size = pill.fittingSize
            place(pill, NSRect(x: x - size.width, y: (centreY - size.height / 2).rounded(), width: size.width, height: size.height))
            x = pill.frame.minX - FabricMetric.listTrailingGap
        } else if let dot {
            let side = dot.kind.diameter
            place(dot, NSRect(x: x - side, y: (centreY - side / 2).rounded(), width: side, height: side))
            x = dot.frame.minX - FabricMetric.listTrailingGap
        }
        for (index, view) in trailingViews.enumerated().reversed() {
            guard let image = view.image else {
                view.isHidden = true
                continue
            }
            // The draft pencil leads the slot and goes first: never at the cost of the name's 80 pt (C-241).
            if trailing.indices.contains(index), trailing[index] == .draft,
                x - image.size.width - FabricMetric.listTrailingGap - nameStart < SidebarRowMetrics.draftNameFloor {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            place(view, NSRect(x: x - image.size.width, y: (centreY - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height))
            x = view.frame.minX - FabricMetric.listTrailingGap
        }
        return x
    }

    /// Slack's sidebar pencil `side` points tall, centred in its icon slot, which is wider than the glyph.
    private static func draftMark(side: CGFloat) -> NSImage {
        let glyph = IconOutline.draftPencil.image(side: side)
        let width = (side * 20 / 14).rounded()
        let image = NSImage(size: NSSize(width: width, height: side), flipped: false) { _ in
            glyph.draw(in: NSRect(x: (width - side) / 2, y: 0, width: side, height: side))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// What VoiceOver reads for the row ("Design Review, 3 unread, Ava: the plan"; "Ava Chen, Away, …" where the avatar
    /// draws the person's presence), through its target: what the mark shows a sighted person is read too.
    package var spokenLabel: String? {
        let presence: PresenceMark? =
            switch avatar.mark {
            case .presence(let mark): mark
            case .none, .badge: nil
            }
        return item.map {
            var label = RoomListText.accessibilityLabel(of: $0, presence: presence, locale: locale)
            if trailing.contains(.draft) {
                label += ", " + L10n.a11yRoomDraft()
            }
            switch invitationDeclineStatus {
            case .pending: return label + ", Declining invitation"
            case .refused: return label + ", Couldn’t decline invitation"
            case nil: return label
            }
        }
    }

    /// An invitation's operation changes its existing mark and spoken status independently of its list data.
    func showInvitationDecline(_ status: InvitationDeclineStatus?) {
        guard item?.section == .invites, item?.standing != .knocked, invitationDeclineStatus != status else { return }
        invitationDeclineStatus = status
        restyle()
    }

    /// Forgets the item and its avatar before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        if swipeActionsView != nil {
            Log.ui.notice("swipe strip closed: the row was reused")
        }
        removeSwipe()
        releaseAvatar()
        memberStack?.first.releasePhoto()
        memberStack?.second.releasePhoto()
        memberStack?.isHidden = true
        findResult = false
        removeDraftButton()
        resumeDraft = nil
        item = nil
        invitationDeclineStatus = nil
        hovered = false
        keyboardFocused = false
        accessibilityFocus = .unfocused
        onPress = { false }
        onAccessibilityFocus = { _ in }
        pressTarget.actions = { nil }
        holdsActions = false
        onMore = nil
        for case let button as IconButton in actionsBar?.buttons ?? [] { button.resetHover() }
        readAction = nil
    }

    /// A row the table lets go of without reusing it gives its avatar back too, so no avatar interest outlives its row
    /// (C78, CR-W13-170).
    isolated deinit {
        releaseAvatar()
    }
}

/// The weight a row's name draws in (3.4.4): Regular when read, Black when unread with alerts on, on the selected pill
/// as well, in the pill's text colour, as Slack's selected row reads while it holds unread messages (the atlas's
/// self-reminder, its window not key); an open conversation that is read is Regular (owner-01, owner-02). A row with
/// alerts hidden or a held row never turns Black.
nonisolated package enum RowNameWeight: Sendable, Equatable {
    /// Regular, `listText`.
    case read
    /// Black, `listTextUnread`.
    case unread
    /// Regular, the selected text role.
    case selected
    /// Black, the selected text role.
    case selectedUnread

    init(item: RoomListItem?, selected: Bool) {
        let bold = item.map(Self.isBold) ?? false
        if selected {
            self = bold ? .selectedUnread : .selected
        } else {
            self = bold ? .unread : .read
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

    var role: TextRole {
        switch self {
        case .read: .listRow
        case .unread, .selectedUnread: .listRowUnread
        case .selected: .listRowSelected
        }
    }
}

/// The feedback attributed to a pending or refused decline of one invitation.
nonisolated package enum InvitationDeclineStatus: Sendable, Equatable {
    /// Decline has not been confirmed.
    case pending
    /// The invitation stayed in place after a failure.
    case refused
}

/// A glyph of the compact row's trailing slot (3.4.4), in slot order. Alerts hidden is no slot glyph: its `bell.slash`
/// follows the name, as on Slack's muted channels.
nonisolated package enum TrailingMark: Sendable, Hashable {
    /// Degraded federation: `exclamationmark.triangle` in `listMeta`.
    case degraded
    /// Not delivered: `exclamationmark.circle.fill` in `listFailure`.
    case notDelivered
    /// An invitation awaiting the server's answer shows the same clock as its standing strip.
    case awaitingDecline
    /// An unsent draft in the conversation or one of its threads: Slack's sidebar pencil (`IconOutline.draftPencil`) in
    /// `listMeta`, leading the slot and the first mark to go when the name would get less than 80 pt (C-241).
    case draft

    /// The marks `item` carries, in slot order.
    static func marks(of item: RoomListItem, invitationDecline: InvitationDeclineStatus? = nil, draft: Bool = false) -> [TrailingMark] {
        var marks: [TrailingMark] = draft && item.standing == .member ? [.draft] : []
        if case .degraded = item.health {
            marks.append(.degraded)
        }
        // A message waiting for a suspension to lift is not a failure: its preview says so, with no red mark (C-244).
        if item.sendQueue == .failed, !Self.waitsForSuspension(item) {
            marks.append(.notDelivered)
        }
        if invitationDecline == .pending {
            marks.append(.awaitingDecline)
        }
        if invitationDecline == .refused, !marks.contains(.degraded) {
            marks.append(.degraded)
        }
        return marks
    }

    /// Whether the row's latest message waits only for the account's suspension to lift.
    private static func waitsForSuspension(_ item: RoomListItem) -> Bool {
        if case .waitingSuspended = item.preview { true } else { false }
    }

    var symbol: SymbolName {
        switch self {
        case .degraded: .exclamationmarkTriangle
        case .awaitingDecline: .clock
        case .draft: .pencil
        case .notDelivered: .exclamationmarkCircleFill
        }
    }

    /// The role on an unselected row.
    var role: ThemeColourRole {
        switch self {
        case .degraded, .awaitingDecline, .draft: .listMeta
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

/// Reports actual mounted view frames to the background-window driver.
extension RoomListRowView: SuiteSwipeRow {
    /// The existing title's visible frame after the row slides and truncates.
    package var suiteSwipeTitleFrame: CGRect { partFrames.name }

    /// The current action targets in the row's native view hierarchy.
    package var suiteSwipeButtons: [NSButton] { swipeActionsView?.buttons ?? [] }
}

/// What a compact row's leading slot shows (C34): the join rule's glyph for a room; the person's avatar for a
/// one-to-one direct conversation; the count tile for an unnamed direct conversation with two or more others (its
/// title lists them, `otherMembers`), or its own photo when it has an `m.room.avatar` (C28 rules 2 and 3); the server
/// notices room's monogram with the seal badge; a space invitation's avatar.
nonisolated package enum RowLeading: Sendable, Equatable {
    /// `number` or `lock`.
    case glyph(RoomAccessGlyph)
    /// The person's avatar.
    case person
    /// The count tile with the number of other members.
    case countTile(Int)
    /// A direct conversation with two or more others that has its own `m.room.avatar`: that photo (C28 rule 3).
    case groupPhoto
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
        } else if case .person = item.face {
            // A person's conversation, marked direct or not (no name or picture of its own, one other person, joined,
            // invited or left): their avatar, as everywhere else (`ConversationFaces`).
            self = .person
        } else if item.directness == .direct {
            if let others = item.otherMembers, others >= 2 {
                if case .media = item.avatar {
                    self = .groupPhoto
                } else {
                    self = .countTile(others)
                }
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
nonisolated package enum PreviewLines {
    /// The width `text` takes on one line in `font`, as `split` flattens it, trailing white space aside.
    static func extent(_ text: String, font: NSFont) -> CGFloat {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !flat.isEmpty else {
            return 0
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: flat, attributes: [.font: font]) as CFAttributedString)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }

    /// How many lines `text` lays out on in `font` at `width`: none for no text, two at most.
    package static func count(_ text: String, font: NSFont, width: CGFloat) -> Int {
        let lines = split(text, font: font, firstWidth: width)
        if lines.first.isEmpty {
            return 0
        }
        return lines.second == nil ? 1 : 2
    }

    /// `text` broken by word into the lines that fit `width` in `font`, as many as it takes.
    static func wrap(_ text: String, font: NSFont, width: CGFloat) -> [String] {
        var lines: [String] = []
        var rest: String? = text
        while let current = rest, !current.isEmpty {
            let line = split(current, font: font, firstWidth: width)
            lines.append(line.first)
            rest = line.second
        }
        return lines
    }

    /// Avoid stranding a short word on the last line. Only move the break if the whole message still fits.
    static func preview(_ text: String, font: NSFont, width: CGFloat) -> (first: String, second: String?) {
        let lines = split(text, font: font, firstWidth: width)
        guard let tail = lines.second, tail.utf16.count < 16, extent(tail, font: font) < width / 4 else { return lines }
        let shorter = split(text, font: font, firstWidth: width * 3 / 4)
        guard let rest = shorter.second, extent(rest, font: font) <= width else { return lines }
        return shorter
    }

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

/// How a standard row's name wraps, as Slack's DMs list's does: by word, freely, short of the time and the suffix.
nonisolated package enum StandardRowName {
    static func needsMoreRoom(_ title: String, font: NSFont, width: CGFloat) -> Bool {
        guard let secondLine = PreviewLines.split(title, font: font, firstWidth: width).second else { return false }
        return PreviewLines.split(secondLine, font: font, firstWidth: width).second != nil
    }

    /// The lines the name of `item`, titled `title`, takes in a row whose text may run `width` to the trailing inset and
    /// whose time reads `time`.
    package static func lines(of item: RoomListItem, title: String, time: String, width: CGFloat, listSize: ListSize) -> Int {
        Measurement(item: item, title: title, time: time, listSize: listSize).lines(at: width)
    }

    /// The name, time and suffix have the same font and unwrapped extents throughout a width change.
    struct Measurement {
        let title: String
        private let font: NSFont
        private let extent: CGFloat
        private let timeWidth: CGFloat
        private let suffixWidth: CGFloat
        private let keepsDate: Bool
        private let hasHandle: Bool

        init(item: RoomListItem, title: String, time: String, listSize: ListSize) {
            self.title = title
            let unread = RowNameWeight.isBold(item)
            let timeFont = FabricFont.font(size: StandardRowGeometry.timeSize, weight: unread ? .bold : .regular, design: .standard)
            timeWidth = time.isEmpty ? 0 : PreviewLines.extent(time, font: timeFont) + StandardRowGeometry.nameTimeGap
            let suffixFont = FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
            suffixWidth = RoomListText.suffix(of: item).map { PreviewLines.extent("\u{00A0}" + $0, font: suffixFont) } ?? 0
            font = FabricFont.font(unread ? .listRowUnread : .listSection, list: listSize)
            extent = PreviewLines.extent(title, font: font)
            keepsDate = item.directMessageDate != nil
            hasHandle = item.addressLabel != nil
        }

        func lines(at width: CGFloat) -> Int {
            let afterTime = width - timeWidth - suffixWidth
            if extent + 1 <= afterTime { return 1 }
            if hasHandle { return 2 }
            let available = keepsDate && needsMoreRoom(title, font: font, width: afterTime) ? width - suffixWidth : afterTime
            if extent + 1 <= available { return 1 }
            return max(PreviewLines.count(title, font: font, width: available), 1)
        }
    }
}

/// How tall room rows are (ES 1.8.4; DESIGN.md 3.4.4).
nonisolated package enum RoomListDensity: Sendable, Equatable {
    /// Slack's list with previews, its DMs list: each row as tall as its name's lines and its preview's, at most two
    /// (`StandardRowGeometry`). The DMs view draws it.
    case standard
    /// Slack's Home list: 28 pt rows with the name alone (24 small, 32 large), the only rows the Home list draws.
    case compact

    /// The height of a row at `listSize` whose preview lays out on `previewLines` lines (standard rows only).
    package func rowHeight(_ listSize: ListSize = .medium, previewLines: Int = 0, nameLines: Int = 1) -> CGFloat {
        switch self {
        case .standard: StandardRowGeometry.height(previewLines: previewLines, nameLines: nameLines)
        case .compact: listSize.rowPitch
        }
    }
}

extension AvatarContent {
    /// The picture of a conversation the account is in, by who it is drawn as (C28; `ConversationFaces`): a person's
    /// conversation its person's default avatar until their photo arrives, a group its first other member's, the neutral
    /// tile while the person is not known yet, a room its monogram. The sidebar's rows and the space's conversation list
    /// draw a conversation by this one rule (the owner's report of 2026-11-24).
    package static func conversation(face: ConversationFace?, roomID: String, title: String) -> AvatarContent {
        switch face {
        case .person(let user): .defaultAvatar(userID: user)
        case .group(let lead, _): .defaultAvatar(userID: lead)
        case .personNotKnown: .personNotKnown
        case .room, nil: .roomMonogram(roomID: roomID, name: title)
        }
    }
}
