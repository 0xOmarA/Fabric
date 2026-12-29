package import AppKit
package import FabricCore
package import FabricComponents
internal import FabricPresentation
package import FabricPlatform
internal import FabricStrings
internal import FabricTextLayout

/// The rail's three views of the list (DESIGN.md 3.3.4, 3.5.1).
nonisolated package enum RailTab: Sendable, Hashable, CaseIterable {
    /// Every conversation of the scope.
    case home
    case directMessages
    /// The rooms that mention the user.
    case mentions

    /// The tile's glyph, outline at rest and filled while selected (C31), as Slack's chosen tab fills its glyph
    /// (shell/016): Slack's own 17 x 17 pt house and bubbles (shell/002), which SF Symbols has no match for, and
    /// `at.circle` and `at.circle.fill` at 17 pt for Mentions.
    @MainActor
    func glyph(selected: Bool) -> NSImage? {
        switch (self, selected) {
        case (.home, false): SlackGlyph.home.image(label: label)
        case (.home, true): SlackGlyph.homeFilled.image(label: label)
        case (.directMessages, false): SlackGlyph.directMessages.image(label: label)
        case (.directMessages, true): SlackGlyph.directMessagesFilled.image(label: label)
        case (.mentions, false): FabricSymbol.image(SymbolUse(.bell, 17))
        case (.mentions, true): FabricSymbol.image(SymbolUse(.bellFill, 17))
        }
    }

    /// The label under the tile, which VoiceOver reads for the tab and announces when the list's view changes to it.
    package var label: String {
        switch self {
        case .home: L10n.railHome()
        case .directMessages: L10n.railDirectMessages()
        case .mentions: L10n.activityInboxTitle()
        }
    }
}

/// What a rail tile is (C31's five kinds).
nonisolated package enum RailTileKind: Sendable, Hashable {
    /// Home, DMs or Mentions.
    case tab(RailTab)
    case account
    /// A top-level space.
    case space(RoomId)
    /// The + circle.
    case create
    /// The own avatar.
    case profile
}

/// What the rail shows of the window's account: the account tile's letter and tooltip, and the own avatar.
nonisolated package struct RailAccount: Sendable, Hashable {
    /// The user ID, the account tile's VoiceOver label.
    package let user: String
    /// The first letter of the account's server name, uppercased.
    package let serverInitial: String
    /// The display name, for the own avatar's monogram and label.
    package let displayName: String?

    /// The account of `user` on `server`, named `displayName`.
    package init(user: String, server: String, displayName: String?, locale: Locale) {
        self.user = user
        serverInitial = server.first.map { String($0).uppercased(with: locale) } ?? ""
        self.displayName = displayName
    }
}

/// One rail tile (DESIGN.md C31): a borderless, layer-drawn button 36 pt square with `railTileRadius` continuous corners,
/// whose fill and glyph follow its kind and state. Colours resolve from roles at draw time. A space tile is Slack's
/// workspace switcher tile (shell/020, sidebar/001): 36 pt at `railSpaceTileRadius`, flat, the space's photo or, with
/// none, Slack's workspace initials in dark `accountTileText` on the flat grey `accountTile`, as the account tile draws
/// its letter; while chosen a 2 pt ring 2 pt outside it.
package final class RailTileButton: KeyStopButton, PointerHoverable {
    package let kind: RailTileKind
    /// The hover, by the rule of `receivesClick(at:)` (C31's hover looks), in any window as the message hover bar's
    /// is: one hover for the tile and, on a tab, its caption and the space between them (the owner's report 15).
    package let hover = PointerHover(activity: .activeAlways)
    /// Whether the pointer is over the tile where a click would reach it, while the tile is enabled.
    package private(set) var isHovered = false
    /// Whether AppKit tracks a click on the tile with the pointer inside it.
    package private(set) var isPressed = false
    /// Whether the menu the tile opens shows (the account tile's, the + circle's and the own avatar's): the rail sets it
    /// around the menu. The account tile and the own avatar keep their hover ring while it shows, and the + turns into
    /// a close mark (C31).
    package var isMenuOpen = false {
        didSet {
            guard isMenuOpen != oldValue else {
                return
            }
            refresh()
            turnPlus()
        }
    }
    /// The window's motion setting: under Reduce Motion the + becomes a close mark without turning (C31, 2.10).
    package var motion = MotionSetting.standard
    /// Whether the tile shows its keyboard focus ring (`keyboardFocusChanged(_:)`).
    package private(set) var showsFocusRing = false
    /// Whether the tile shows the chosen view or space.
    package var isChosen = false {
        didSet {
            guard isChosen != oldValue else {
                return
            }
            // VoiceOver says which tile is selected: a space tile as a tab tile does (`RailView.choose(_:)`).
            switch kind {
            case .space:
                setVoiceOverValue(isChosen)
                needsLayout = true
            case .create: setVoiceOverValue(isChosen)
            default: break
            }
            refresh()
        }
    }
    /// Whether the tile draws the chosen look now, read from what its layers paint (tests and diagnostics): a tab tile's
    /// `railTileSelected` square, a space tile's outline. A tile pressed draws the hover fill, not the
    /// chosen square (DECISIONS.md, Motion).
    package var drawsChosen: Bool {
        var selected = false
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isSpace = if case .space = kind { true } else { false }
            let chosen = isSpace ? roleColour(.railLabel) : roleColour(.railTileSelected)
            selected = decoration.drawsChosen(chosen.cgColor)
        }
        return selected
    }
    /// The own avatar remains mounted in its native button.
    private let avatar: AvatarView?
    /// What a space tile shows (tests read it back).
    package private(set) var spaceFace = SpaceTileFace.none
    /// The kit paints the current C31 state around the native control.
    private lazy var decoration: ActionButtonView.RailTileDecoration = {
        /// The decoration kind of this tile's kind.
        let appearance: ActionButtonView.RailTileDecoration.Kind = switch kind {
        case .tab: .tab
        case .account: .account
        case .space: .space
        case .create: .create
        case .profile: .profile
        }
        return ActionButtonView.RailTileDecoration(
            button: self, kind: appearance,
            measure: .init(radius: Self.radius(of: kind), ringWidth: 2, ringRadius: 12),
            font: FabricFont.font(.accountTileInitial))
    }()
    /// The native text field that draws the resolved monogram.
    private var letter: NSTextField { decoration.initials }
    /// A space tile's mention count, at its top trailing corner.
    private var markPill: CountPillView?
    /// The part of the space viewport clear of clipping, in tile coordinates. Nil for standalone tiles.
    var spaceBadgeArea: CGRect? {
        didSet {
            if spaceBadgeArea != oldValue {
                decoration.placeUnreadDot(in: markDotFrame)
                placeCountBadge()
            }
        }
    }
    /// What a space tile marks (3.5.3): its rooms with mentions, else a dot while one is unread with alerts on.
    package var spaceMark = SpaceTileMark.none {
        didSet {
            guard spaceMark != oldValue else {
                return
            }
            applyMark()
        }
    }
    /// A tab tile's count (3.5.3): the Mentions tab's rooms with a highlight; none while 0.
    package var tabCount = 0 {
        didSet {
            guard tabCount != oldValue else {
                return
            }
            applyMark()
        }
    }
    /// A thread-only Activity mark when numeric thread counts are off.
    package var tabShowsDot = false {
        didSet { if tabShowsDot != oldValue { applyMark() } }
    }

    /// Whether the tile keeps its count and dot to itself: true while the window's account is locked, so no
    /// conversation-derived count shows or is read on a disabled tile (3.20.6). The mark and count stay stored and show
    /// again when the lock lifts.
    package var hidesMarks = false {
        didSet {
            guard hidesMarks != oldValue else {
                return
            }
            applyMark()
        }
    }
    /// The space's name, which the tile's label leads with.
    private var spaceName = ""
    /// The display options' contrast the tile's colours resolve at: under Increase Contrast every rail role takes its
    /// increased-contrast value and the selected tab tile gains its 1 pt inner edge (C31), which no offscreen
    /// appearance reports (2.6, 5.4). The rail gives its tiles the window's options.
    package var contrast = ContrastSetting.standard {
        didSet {
            guard contrast != oldValue else {
                return
            }
            avatar?.contrast = contrast
            markPill?.removeFromSuperview()
            markPill = nil
            switch kind {
            case .space, .tab: applyMark()
            case .account, .create, .profile: refresh()
            }
        }
    }

    package init(kind: RailTileKind) {
        self.kind = kind
        switch kind {
        case .profile: avatar = AvatarView(side: FabricMetric.railTile, surface: .field)
        case .tab, .account, .create, .space: avatar = nil
        }
        let side = Self.side(of: kind)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        if let avatar {
            avatar.frame = bounds
            addSubview(avatar)
        }
        (cell as? SetupPointerButtonCell)?.highlightChanged = { [weak self] pressed in
            self?.pressChanged(pressed)
        }
        hover.install(on: self)
        switch kind {
        case .tab: identifier = ShellIdentifier.railTab
        case .space: identifier = ShellIdentifier.railSpace
        case .account, .profile: identifier = ShellIdentifier.railTile
        case .create: identifier = ShellIdentifier.railCreate
        }
        refresh()
    }

    /// Tiles are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that reports AppKit's highlight while it tracks a click (`SetupPointerButtonCell`).
    override package class var cellClass: AnyClass? {
        get { SetupPointerButtonCell.self }
        set {}
    }

    /// A disabled tile drops its hover and its hand.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                pointerHoverChanged(false)
            }
        }
    }

    /// The pointer came over the tile where a click would reach it, or left it: the hover look of the tile's kind while it
    /// is enabled. The pointing hand is `KeyStopButton`'s (`PointerHand`), as on every key-stop control.
    package func pointerHoverChanged(_ hovered: Bool) {
        let shown = hovered && isEnabled
        guard shown != isHovered else {
            return
        }
        isHovered = shown
        refresh()
        onHoverChanged?(shown)
    }

    /// Hears the hover come and go (the account tile's switcher card).
    package var onHoverChanged: ((Bool) -> Void)?

    /// What a click and the hover reach beyond the tile's square, in the tile's coordinates: a tab tile's label and the
    /// gap above it, which `RailView` sets at each layout (the owner's report 15 of 2026-11-22: only the icon reacted).
    /// Nil on every other tile.
    package var labelReach: CGRect?

    /// A click: AppKit tracks it until the tile is released, then the press is whatever the cell's highlight is now, so
    /// no route AppKit ends the press by leaves the tile drawing the pressed (chosen) fill (row K13, 2026-11-17). A tab
    /// tile with a label tracks the click over its square and its label as one target (`trackReach(_:)`).
    override package func mouseDown(with event: NSEvent) {
        if let labelReach, isEnabled {
            trackReach(bounds.union(labelReach))
            return
        }
        super.mouseDown(with: event)
        pressChanged(cell?.isHighlighted ?? false)
    }

    /// Tracks a click over `area`, the square and the label: pressed while the pointer is inside it, the tab chosen
    /// on release inside it, nothing when released outside, a drag out and back in pressing it again (rule 6).
    private func trackReach(_ area: CGRect) {
        var inside = true
        highlight(true)
        pressChanged(true)
        while let next = FormKit.window(of: self)?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            inside = area.contains(convert(next.locationInWindow, from: nil))
            highlight(inside)
            pressChanged(inside)
            if next.type == .leftMouseUp {
                break
            }
        }
        highlight(false)
        pressChanged(false)
        if inside {
            sendAction(action, to: target)
        }
    }

    /// AppKit's highlight changed: it tracks a click with the pointer inside the tile, or stopped.
    private func pressChanged(_ pressed: Bool) {
        guard pressed != isPressed else {
            return
        }
        isPressed = pressed
        refresh()
    }

    /// The tile gained or lost keyboard focus where it shows: as the key window's first responder while Keyboard
    /// Navigation draws focus. The ring hides in an inactive window (3.32.5, 3.0).
    package func keyboardFocusChanged(_ focused: Bool) {
        guard focused != showsFocusRing else {
            return
        }
        showsFocusRing = focused
        refresh()
    }

    /// Whether the tile holds the keyboard focus of its key window now.
    private var holdsKeyboardFocus: Bool {
        guard let window = FormKit.window(of: self), window.isKeyWindow, window.firstResponder === self else {
            return false
        }
        return ShellWindow.keyboardNavigation(for: self)
    }

    /// The tile took the focus.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        keyboardFocusChanged(holdsKeyboardFocus)
        return became
    }

    /// The tile gave the focus up.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            keyboardFocusChanged(false)
        }
        return resigned
    }

    /// The tile follows its window becoming key or not, so its ring hides while the window is inactive.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers = []
        guard let window = FormKit.window(of: self) else {
            keyboardFocusChanged(false)
            return
        }
        keyObservers = [
            NotificationObservation(
                center: .default, names: [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification], object: window, delivery: .duringPost
            ) { [weak self] in
                guard let self else {
                    return
                }
                self.keyboardFocusChanged(self.holdsKeyboardFocus)
            }
        ]
        keyboardFocusChanged(holdsKeyboardFocus)
    }

    /// The window observations of `viewDidMoveToWindow()`, which end with them.
    private var keyObservers: [NotificationObservation] = []

    /// Turns the + into a close mark while its menu shows and back after: 45 degrees over `quick`, or at once under
    /// Reduce Motion (C31; `sidebar/013`).
    private func turnPlus() {
        decoration.turn(menuOpen: isMenuOpen, duration: motion == .standard ? MotionToken.quick.seconds : 0)
    }

    /// The plus's turn while it runs (tests read it), nil once it ended or under Reduce Motion.
    package var plusTurn: CAAnimation? { decoration.plusTurn }

    /// The plus's angle in radians, 0 at rest.
    package var plusAngle: CGFloat { decoration.plusAngle }

    /// The cover's fill, absent while hidden.
    package var coverFill: CGColor? { decoration.coverFill }

    /// The + of the create tile: Slack's 20-unit plus icon at its full 20 px, as the rail draws it.
    private static let createGlyphWidth: CGFloat = 20

    /// The hover ring around an account or profile tile.
    package var ringStroke: CGColor? { decoration.ringStroke }

    /// The currently drawn keyboard focus stroke and bounds, if visible.
    package var drawnFocusRing: (colour: CGColor?, bounds: CGRect)? { decoration.drawnFocusRing }

    /// Shows the account's letter; Slack's switcher card stands for its tooltip.
    package func show(account: RailAccount) {
        letter.stringValue = account.serverInitial
        setVoiceOverLabel(account.user)
        needsLayout = true
    }

    /// The account tile's letter (tests read it back).
    package var accountInitial: String {
        letter.stringValue
    }

    /// Names no account: the account tile's letter, the own avatar's picture and presence, and the tooltip and VoiceOver
    /// label of either go, as on a rail that never showed an account.
    package func showNoAccount() {
        letter.stringValue = ""
        avatar?.show(.personNotKnown)
        avatar?.mark = .none
        ownName = nil
        slackTooltip = nil
        setVoiceOverLabel(nil)
        needsLayout = true
    }

    /// The side of a tile of `kind`: `railSpaceTile` for a space (Slack's workspace switcher's 36 pt), `railTile` (36)
    /// for every other tile.
    package static func side(of kind: RailTileKind) -> CGFloat {
        if case .space = kind {
            return FabricMetric.railSpaceTile
        }
        return FabricMetric.railTile
    }

    /// The corner radius of a tile of `kind`: 8 for a space, a circle for the +, 10 for every other tile.
    package static func radius(of kind: RailTileKind) -> CGFloat {
        switch kind {
        case .space: FabricMetric.railSpaceTileRadius
        case .create: FabricMetric.railTile / 2
        case .tab, .account, .profile: FabricMetric.railTileRadius
        }
    }

    /// What the own avatar tile's avatar shows; nil on every other tile (tests read it).
    package var avatarContent: AvatarContent? {
        avatar?.content
    }

    /// Shows the user's avatar.
    package func show(avatar content: AvatarContent, label: String) {
        avatar?.show(content)
        ownName = label
        refreshOwnTooltip()
        setVoiceOverLabel(label)
    }

    /// The own avatar's name, which its tooltip shows.
    private var ownName: String?

    /// Shows the own avatar's presence dot (C29), or none.
    package func show(presence: PresenceMark?) {
        avatar?.mark = presence.map(AvatarMark.presence) ?? .none
        refreshOwnTooltip()
    }

    /// Slack's tooltip over the own avatar: the name and the presence dot after it.
    private func refreshOwnTooltip() {
        guard let ownName else { return }
        slackTooltip = SlackTooltip(ownName, dot: presence.map { $0 == .online ? .active : .away })
    }

    /// The presence dot the own avatar shows.
    package var presence: PresenceMark? {
        if case .presence(let mark) = avatar?.mark {
            return mark
        }
        return nil
    }

    /// Shows a space's initials (Slack's workspace initials of `name`, or `face` when the rail set this space apart from
    /// another with the same initials) on the flat grey tile, named `label`. With `keepingPhoto` a photo the tile shows
    /// stays, and only its initials behind it, tooltip and label change (the space was renamed, its photo was not).
    package func show(space: RoomId, name: String, label: String, locale: Locale, face: MonogramFace? = nil, keepingPhoto: Bool = false) {
        let initials = face ?? SpaceTileInitials.face(name: name, roomID: space.rawValue, locale: locale)
        if !keepingPhoto || spaceFace != .photo {
            spaceFace = .initials(initials)
            decoration.setPhoto(nil)
            letter.isHidden = false
        }
        letter.stringValue = initials.text
        letter.font = Self.initialsFont(initials)
        // The space's name, as Slack's workspace tile names its workspace; VoiceOver reads the label with the mark.
        slackTooltip = SlackTooltip(name)
        setAccessibilityLabel(label)
        spaceName = label
        applyMark()
        refresh()
        needsLayout = true
    }

    /// A space tile's flat fill as drawn: `accountTile` under its initials, nil under a photo (tests read it back).
    package var faceFill: CGColor? { decoration.faceFill }

    /// The initials a space tile or the account tile draws, and their colour; nil while a photo shows (tests read it
    /// back).
    package var drawnInitials: (text: String, colour: NSColor?)? {
        switch kind {
        case .account, .space: letter.isHidden ? nil : (letter.stringValue, letter.textColor)
        case .tab, .create, .profile: nil
        }
    }

    /// Shows a space's photo in place of its initials.
    package func show(photo: CGImage) {
        spaceFace = .photo
        decoration.setPhoto(photo)
        letter.isHidden = true
        refresh()
    }

    /// A single letter or emoji uses the account font. Two or three initials share the tile's smaller measures.
    package static func initialsFont(_ face: MonogramFace) -> NSFont {
        switch face.text.count {
        case ...1: FabricFont.font(.accountTileInitial)
        case 2: FabricFont.font(size: ActionButtonView.RailTileDecoration.twoInitialsSize, weight: .bold, design: .standard)
        default: FabricFont.font(size: ActionButtonView.RailTileDecoration.threeInitialsSize, weight: .heavy, design: .standard)
        }
    }

    /// The unread dot's frame in the tile, if one is shown.
    package var markDotFrame: CGRect? {
        guard hasUnreadDot else { return nil }
        // Keep the unread dot separate from the chosen space's outline.
        let offset: CGFloat = if case .space = kind, isChosen { 5 } else { 0 }
        return visibleBadgeFrame(decoration.dotFrame.offsetBy(dx: offset, dy: 0))
    }

    /// Whether the tile has an unread dot, before clipping its position.
    private var hasUnreadDot: Bool { (spaceMark == .dot || tabShowsDot) && !hidesMarks }

    /// The mention count drawn on a space tile, nil without one (tests read it back).
    package var markCount: Int? {
        guard let markPill, !markPill.isHidden else {
            return nil
        }
        return markPill.count
    }

    /// The bounds of the painted count, absent when the viewport obscures it.
    package var paintedCountFrame: CGRect? {
        guard let markPill, !markPill.isHidden, markPill.alphaValue > 0 else { return nil }
        return markPill.frame
    }

    /// Shows the space's mark, or a tab's count, and names it in the tile's label.
    private func applyMark() {
        if case .tab(let tab) = kind {
            applyTabCount(of: tab)
            return
        }
        guard case .space = kind else {
            return
        }
        switch hidesMarks ? SpaceTileMark.none : spaceMark {
        case .none:
            markPill?.isHidden = true
            setVoiceOverLabel(spaceName)
        case .dot:
            markPill?.isHidden = true
            setVoiceOverLabel([spaceName, L10n.a11yUnreadQuiet()].joined(separator: ", "))
        case .mentions(let count):
            if markPill == nil {
                let pill = CountPillView(style: .rail, count: count, contrast: contrast)
                addSubview(pill)
                markPill = pill
            }
            markPill?.show(.count(count))
            markPill?.isHidden = false
            setVoiceOverLabel([spaceName, L10n.a11yMentionCount(count: count)].joined(separator: ", "))
        }
        needsLayout = true
        refresh()
    }

    /// Shows `tab`'s count as the space tiles show theirs (C29's count pill at the top trailing corner) and reads it after
    /// the tab's name; none while it is 0.
    private func applyTabCount(of tab: RailTab) {
        guard tabCount > 0, !hidesMarks else {
            markPill?.isHidden = true
            setVoiceOverLabel(tabShowsDot && !hidesMarks ? [tab.label, L10n.a11yUnreadQuiet()].joined(separator: ", ") : tab.label)
            needsLayout = true
            refresh()
            return
        }
        if markPill == nil {
            let pill = CountPillView(style: .rail, count: tabCount, contrast: contrast)
            addSubview(pill)
            markPill = pill
        }
        markPill?.show(.count(min(tabCount, 100)))
        markPill?.isHidden = false
        setVoiceOverLabel([tab.label, L10n.activityInboxCount(count: tabCount)].joined(separator: ", "))
        needsLayout = true
        refresh()
    }

    /// Places the kit's plate and the optional shared count mark at the native tile's bounds.
    override package func layout() {
        super.layout()
        let frame = markDotFrame
        decoration.place(unread: frame != nil, unreadFrame: frame)
        placeCountBadge()
    }

    /// Show the count only where it fits in full.
    private func placeCountBadge() {
        guard let markPill, !markPill.isHidden else { return }
        let preferred = decoration.badgeFrame(size: markPill.fittingSize)
        if let frame = visibleBadgeFrame(preferred) {
            markPill.frame = frame
            if markPill.alphaValue != 1 { markPill.alphaValue = 1 }
        } else if markPill.alphaValue != 0 {
            markPill.alphaValue = 0
        }
    }

    /// Fits a badge within the unobscured part of the space viewport.
    private func visibleBadgeFrame(_ preferred: CGRect) -> CGRect? {
        guard let area = spaceBadgeArea else { return preferred }
        let adjustment = isFlipped ? max(ceil(area.minY) - preferred.minY, 0) : min(floor(area.maxY) - preferred.maxY, 0)
        let frame = preferred.offsetBy(dx: 0, dy: adjustment)
        return area.contains(frame) ? frame : nil
    }

    /// The chosen space's plate as laid out, in the tile's coordinates, when selected.
    package var plateBounds: CGRect? { decoration.plateBounds }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// The colour of the theme's `role` at the tile's contrast.
    private func roleColour(_ role: ThemeColourRole) -> NSColor {
        FabricColor.color(.theme(role), contrast: contrast)
    }

    /// Resolves the window's artwork and appearance for the current state.
    private func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
            let edgeRole = ThemeColourRole.railTileSelectedEdge
            let edge = FabricTheme.current.colour(edgeRole).value(in: appearance).map { _ in
                FabricColor.resolved(edgeRole, in: appearance).color.cgColor
            }
            let glyph = switch kind {
            case .tab(let tab): tab.glyph(selected: isChosen)
            case .create: SlackGlyph.plus.image(width: Self.createGlyphWidth, label: L10n.railCreate())
            case .account, .profile, .space: nil as NSImage?
            }
            decoration.paint(
                .init(selected: isChosen, pressed: isPressed, hovered: isHovered, menuOpen: isMenuOpen,
                      focused: showsFocusRing, unread: hasUnreadDot, photo: spaceFace == .photo),
                colours: .init(
                    glyph: kind == .create && !isHovered && !isPressed && !isMenuOpen && !showsFocusRing
                        ? FabricColor.resolved(.railCreateGlyph, in: appearance).color : roleColour(.railGlyph), selected: roleColour(.railTileSelected), hover: roleColour(.railTileHover),
                    account: roleColour(.accountTile), initials: roleColour(.accountTileText), dot: roleColour(.railDot),
                    create: roleColour(.railCreateFill), selectedEdge: edge,
                    accountEdge: FabricColor.draws(.railAccountEdge, in: appearance) ? FabricColor.resolved(.railAccountEdge, in: appearance).color.cgColor : nil,
                    spaceRing: roleColour(.railLabel)),
                image: glyph)
        }
    }
}

package enum SpaceTileFace: Equatable {
    /// Nothing yet.
    case none
    /// These initials in `accountTileText` on the flat `accountTile` grey.
    case initials(MonogramFace)
    case photo
}

/// Slack's workspace initials for a space tile: the first letter of the name's first two words ("Fabric Design" reads
/// "FD", "Research" "R"), uppercased in the locale; a word that is a number gives all its digits, up to two, so
/// "Space 4", "Space 10" and "Space 11" read "S4", "S10" and "S11" and neighbouring tiles never read alike; an emoji the
/// name starts with alone; a name with no letter or digit takes C28's room rule.
nonisolated package enum SpaceTileInitials {
    /// The space's face as an image `side` points square, as its rail tile draws it (Slack's workspace icon in a menu).
    @MainActor
    package static func image(name: String, roomID: String, locale: Locale, side: CGFloat) -> NSImage {
        let face = face(name: name, roomID: roomID, locale: locale)
        let font = RailTileButton.initialsFont(face)
        let scaled = NSFontManager.shared.convert(font, toSize: font.pointSize * side / FabricMetric.railSpaceTile)
        let fill = FabricColor.color(.accountTile)
        let ink = FabricColor.color(.accountTileText)
        return NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: side * iconRadius, yRadius: side * iconRadius).fill()
            let text = NSAttributedString(string: face.text, attributes: [.font: scaled, .foregroundColor: ink])
            let size = text.size()
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }

    /// The space's photo as an image `side` points square, with its rail tile's corners.
    @MainActor
    package static func image(photo: CGImage, side: CGFloat) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: side * iconRadius, yRadius: side * iconRadius).addClip()
            NSGraphicsContext.current?.cgContext.draw(photo, in: rect)
            return true
        }
    }

    /// The icon's corner radius as a share of its side.
    private static let iconRadius: CGFloat = 0.22

    /// The face of the space `name`, whose room ID is `roomID`.
    package static func face(name: String, roomID: String, locale: Locale) -> MonogramFace {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, MonogramInitials.isEmoji(first) {
            return .emoji(String(first))
        }
        let initials = trimmed.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            if word.allSatisfy(\.isNumber) {
                return String(word.prefix(2))
            }
            return word.first(where: { $0.isLetter || $0.isNumber }).map(String.init)
        }
        guard !initials.isEmpty else {
            return MonogramInitials.room(name: name, roomID: roomID, locale: locale)
        }
        return .initials(initials.prefix(2).joined().uppercased(with: locale))
    }

    /// The faces of the rail's spaces, `spaces` in order as names and room IDs: each space's own face, except that
    /// spaces whose initials another space also draws take a distinguishing token from their names (A99: eleven
    /// "Paper Workshop 01" to "11" all read "PW"): the first letter and the name's first number, up to two digits
    /// ("P01"), else the first letter and the initial of the first word where the names part ("Design Team Alpha" and
    /// "Design Team Beta" read "DA" and "DB"). A group no token tells apart keeps its shared initials.
    package static func faces(of spaces: [(name: String, roomID: String)], locale: Locale) -> [MonogramFace] {
        let own = spaces.map { face(name: $0.name, roomID: $0.roomID, locale: locale) }
        var faces = own
        let groups = Dictionary(grouping: own.indices) { own[$0] }
        for (shared, members) in groups where members.count > 1 {
            guard case .initials = shared else {
                continue
            }
            let words = members.map { words(of: spaces[$0].name) }
            let tokens = words.map { distinguishing(in: $0, among: words, locale: locale) }
            for (member, token) in zip(members, tokens) {
                if let token {
                    faces[member] = .initials(token)
                }
            }
        }
        return faces
    }

    /// The words of `name` that draw something: whitespace-separated, each with a letter or a digit.
    private static func words(of name: String) -> [Substring] {
        name.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// The token that sets `words` apart from the other names of its group, `group`: the first letter and the first
    /// number, else the first letter and the initial of the first word where the names part; nil without either.
    private static func distinguishing(in words: [Substring], among group: [[Substring]], locale: Locale) -> String? {
        guard let first = words.first?.first(where: { $0.isLetter || $0.isNumber }) else {
            return nil
        }
        let lead = String(first).uppercased(with: locale)
        if let number = words.dropFirst().first(where: { $0.allSatisfy(\.isNumber) }) {
            return lead + String(number.prefix(2))
        }
        let parting = words.indices.dropFirst().first { index in
            group.contains { other in index >= other.count || other[index].lowercased() != words[index].lowercased() }
        }
        guard let parting, let initial = words[parting].first(where: { $0.isLetter || $0.isNumber }) else {
            return nil
        }
        return lead + String(initial).uppercased(with: locale)
    }
}

/// The rail (DESIGN.md 3.3.4, C31; the owner's word of 2026-11-13: one column, not two): the 70 pt column on the field
/// from the band to the window's bottom, with no background of its own: the account tile, the Home, DMs and Mentions
/// tabs with their labels, then, while the account has spaces, a 24 pt hairline and the space region, whose tiles
/// scroll under the fixed tabs, then the + circle and the own avatar, every tile centred on x 35. Nothing lies left of
/// the rail.
///
/// ```swift
/// let rail = RailView()
/// rail.attach(options: options)
/// rail.show(account: RailAccount(user: "@noor:example.org", server: "example.org", displayName: "Noor", locale: .current))
/// rail.showSpaces(spaces)
/// rail.onTab = { tab in list.show(tab) }
/// ```
package final class RailView: FlippedProgrammaticView {
    package let accountTile = RailTileButton(kind: .account)
    /// The tab tiles, in order.
    package let tabTiles: [RailTileButton] = RailTab.allCases.map { RailTileButton(kind: .tab($0)) }
    /// The Mentions tab's tile, which shows the account's rooms with a highlight (3.5.3).
    package var mentionsTile: RailTileButton? {
        tabTiles.first { $0.kind == .tab(.mentions) }
    }
    /// The tab labels, in the tiles' order.
    private let tabLabels: [NSTextField] = RailTab.allCases.map {
        WindowFieldSurface.RailColumn.caption($0.label, font: FabricFont.font(.railLabel))
    }
    /// Each tab's tile, label and the gap between them, where a click and the hover reach the tile.
    private let tabReaches: [RailTabReach] = RailTab.allCases.map { _ in RailTabReach() }
    /// The space region under the tabs, holding the space tiles, which scroll under the fixed tabs.
    package let spaceRegion = WindowFieldSurface.RailViewport(
        measure: RailSpaceLayout.measure, frame: CGRect(x: 0, y: 0, width: FabricMetric.railWidth, height: 600))
    /// The 24 pt hairline between Mentions and the first space, shown while the account has spaces.
    package let spaceHairline = WindowFieldSurface.RailColumn.rule()
    private static let scrollButtonHeight: CGFloat = 18
    private let spacesUp = IconButton(symbol: SymbolUse(.chevronUp, 11, .bold), label: L10n.spacesScrollUp(), shape: .sectionHeading)
    private let spacesDown = IconButton(symbol: SymbolUse(.chevronDown, 11, .bold), label: L10n.spacesScrollDown(), shape: .sectionHeading)
    /// The window's measured rail placements.
    private let column = WindowFieldSurface.RailColumn(
        tile: FabricMetric.railTile, accountTop: 8, tabTop: 25.5,
        tabPitch: 68, labelGap: 3,
        createFromBottom: 112, avatarFromBottom: 60,
        spaceClearance: RailView.scrollButtonHeight)
    private let updateTile = RailUpdateButton()

    package func followUpdates(_ updates: UpdateCoordinator?, settings: @escaping () -> Void) {
        updateTile.needsSettings = settings
        updateTile.follow(updates)
    }

    /// The + circle.
    package let createTile = RailTileButton(kind: .create)
    /// The own avatar.
    package let profileTile = RailTileButton(kind: .profile)
    /// Whether the account has spaces, which decides whether the hairline and the space region show.
    package var hasSpaces = false {
        didSet {
            guard hasSpaces != oldValue else {
                return
            }
            spaceRegionChanged()
        }
    }
    /// Whether the space region shows under the tabs: while the account has spaces and the rail shows more than the
    /// account tile.
    package var showsSpaces: Bool {
        hasSpaces && !spacesHiddenByShortcut && !showsOnlyTheAccount && spaceRegion.region != nil
    }
    /// The workspace switcher visibility chosen for this window.
    private var spacesHiddenByShortcut = false

    /// Shows or hides the space tiles without changing the current space.
    package func toggleSpacesForShortcut() {
        spacesHiddenByShortcut.toggle()
        spaceRegionChanged()
    }

    /// Whether the corresponding rail button is visible and accepts its normal action.
    package func canOpenShortcutMenu(_ menu: NavigationShortcuts.RailMenu) -> Bool {
        let button = shortcutMenuButton(menu)
        return button.isEnabled && !button.isHiddenOrHasHiddenAncestor
    }

    /// Opens the popup through the owning rail button.
    package func openShortcutMenu(_ menu: NavigationShortcuts.RailMenu) {
        shortcutMenuButton(menu).performClick(nil)
    }

    /// The rail button behind a navigation menu command.
    private func shortcutMenuButton(_ menu: NavigationShortcuts.RailMenu) -> RailTileButton {
        switch menu {
        case .account: accountTile
        case .create: createTile
        case .profile: profileTile
        }
    }

    /// The chosen tab: the list's view, or none while a space is the list's scope.
    package private(set) var chosenTab: RailTab? = .home
    /// Called when a tab is clicked; the window chooses the list's view and marks the tab that shows it.
    package var onTab: (RailTab) -> Void = { _ in }
    /// Called as the pointer comes onto a tab's item (true) and leaves it (false), for Slack's peek card.
    package var onTabHover: (RailTab, Bool) -> Void = { _, _ in }
    /// Called as the pointer comes onto the account tile (true) and leaves it (false), for Slack's switcher card.
    package var onAccountHover: (Bool) -> Void = { _ in }
    /// The account menu, opened from the account tile (3.19).
    package var accountMenu: () -> NSMenu? = { nil }
    /// The create menu, opened from the + circle.
    package var createMenu: () -> NSMenu? = { nil }
    /// The profile menu, opened from the own avatar.
    package var profileMenu: () -> NSMenu? = { nil }
    /// The display options' contrast the rail draws at, from the options `attach(field:options:)` gives it: every tile,
    /// the tab labels and the hosted space tiles follow it (C31, 2.9.9).
    package private(set) var contrast = ContrastSetting.standard {
        didSet {
            guard contrast != oldValue else {
                return
            }
            applyContrast()
        }
    }
    /// The registration with the attached display options.
    private var optionsRegistration: DisplayOptionsRegistration?
    /// The space region whose tiles follow the rail's contrast, while the rail hosts its view.
    private weak var spaceTiles: SpacesRailViewController?

    /// An empty rail.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: FabricMetric.railWidth, height: 600))
        identifier = ShellIdentifier.rail
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.railNavigation())
        tooltipPlacement = .after
        accountTile.target = self
        accountTile.action = #selector(accountClicked(_:))
        accountTile.onHoverChanged = { [weak self] inside in self?.onAccountHover(inside) }
        addSubview(accountTile)
        for (tile, label) in zip(tabTiles, tabLabels) {
            tile.target = self
            tile.action = #selector(tabClicked(_:))
            // Slack's rail tabs show no tooltip: their names are under them.
            tile.setAccessibilityTitleUIElement(label)
            tile.setVoiceOverLabel(label.stringValue)
            tile.setVoiceOverRole(.radioButton)
            addSubview(tile)
            addSubview(label)
        }
        for (reach, (tile, tab)) in zip(tabReaches, zip(tabTiles, RailTab.allCases)) {
            reach.tile = tile
            reach.onHover = { [weak self] inside in self?.onTabHover(tab, inside) }
            addSubview(reach)
        }
        addSubview(spaceHairline)
        for button in [spacesUp, spacesDown] {
            button.isHidden = true
            button.target = self
            button.action = #selector(scrollSpaces(_:))
        }
        addSubview(spacesUp)
        spaceRegion.identifier = ShellIdentifier.spaceRegion
        spaceRegion.isHidden = true
        addSubview(spaceRegion)
        addSubview(spacesDown)
        updateTile.visibilityChanged = { [weak self] in self?.needsLayout = true }
        addSubview(updateTile)
        createTile.target = self
        createTile.action = #selector(createClicked(_:))
        createTile.slackTooltip = SlackTooltip(L10n.tooltipCreateNew())
        createTile.setVoiceOverLabel(L10n.railCreate())
        addSubview(createTile)
        profileTile.target = self
        profileTile.action = #selector(profileClicked(_:))
        addSubview(profileTile)
        choose(.home)
        refreshColours()
    }

    /// The tab group VoiceOver reads the tabs in, named "Views" (DESIGN.md 3.32.2).
    private lazy var views = VoiceOverGroup(role: .tabGroup, label: L10n.a11yRailViews(), host: self, members: tabTiles)

    /// The rail's elements, with the tabs inside their tab group.
    override package func accessibilityChildren() -> [Any]? {
        views.gather(super.accessibilityChildren())
    }

    /// Follow contrast and motion in the tiles, captions and scroll controls.
    package func attach(options: DisplayOptionsSource) {
        optionsRegistration?.cancel()
        optionsRegistration = options.observe { [weak self] changed in
            self?.contrast = changed.contrast
            self?.motion = changed.motion
        }
        contrast = options.options.contrast
        motion = options.options.motion
    }

    /// The window's motion setting, which the + circle turns by.
    private var motion = MotionSetting.standard {
        didSet {
            createTile.motion = motion
        }
    }

    /// Cancels the display options' observation.
    isolated deinit {
        optionsRegistration?.cancel()
    }

    /// Gives every tile, the hosted space tiles included, the rail's contrast, and colours the labels again.
    private func applyContrast() {
        updateTile.contrast = contrast
        for tile in [accountTile, createTile, profileTile] + tabTiles {
            tile.contrast = contrast
        }
        spaceTiles?.contrast = contrast
        refreshColours()
    }

    /// Shows the window's account on the account tile and the own avatar: its photo once decoded (`photo`), its
    /// monogram while it has none or the photo has not arrived.
    package func show(account: RailAccount, photo: CGImage? = nil) {
        accountTile.show(account: account)
        profileTile.show(
            avatar: photo.map(AvatarContent.photo) ?? (try? UserId(account.user)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown,
            label: account.displayName ?? account.user)
    }

    /// What the own avatar shows (tests read it): the photo's image or the monogram.
    package var ownAvatarContent: AvatarContent? {
        profileTile.avatarContent
    }

    /// Names no account (the account the window showed left, and no other is shown yet): the account tile and the own
    /// avatar are as on a rail that never showed an account, with no letter, picture, name or presence.
    package func showNoAccount() {
        accountTile.showNoAccount()
        profileTile.showNoAccount()
    }

    /// Shows the account's presence on the own avatar, as Slack's rail does: filled while online, a ring while away,
    /// none while offline or while the account hides its presence (3.3.4).
    package func showOwnPresence(_ mark: PresenceMark?) {
        profileTile.show(presence: mark)
    }

    /// Hosts `spaces`' region, the session's space tiles, in the rail under the tabs, its tiles at the rail's contrast now and
    /// at every change of the window's options.
    package func showSpaces(_ spaces: SpacesRailViewController) {
        showSpaces(spaces.view)
        spaceTiles = spaces
        spaces.contrast = contrast
        spaceRegion.visibleBoundsChanged = { [weak spaces, weak self] clip in
            spaces?.placeBadges(in: clip)
            self?.placeSpaceButtons()
        }
        spaces.tilesChanged = { [weak self] in
            self?.spaceRegion.needsLayout = true
        }
    }

    /// Hosts `region`, the session's space tiles, in the space region under the tabs, sized to whole tile pitches so no
    /// tile is cut at rest.
    package func showSpaces(_ region: NSView?) {
        spaceTiles = nil
        spaceRegion.visibleBoundsChanged = nil
        spaceRegion.show(region)
        spaceRegionChanged()
    }

    /// The spaces came or went: the hairline and the region show while there are spaces, laid out again.
    private func spaceRegionChanged() {
        spaceRegion.isHidden = !showsSpaces
        placeSpaceButtons()
        needsLayout = true
    }

    /// Keep the arrows outside the viewport. Even a click at their edges must
    /// scroll, without switching the person's space or conversation.
    private func placeSpaceButtons() {
        let active = showsSpaces && spaceTiles != nil
        let overflow = spaceRegion.overflow
        spacesUp.isHidden = !active || !overflow.above
        spacesDown.isHidden = !active || !overflow.below
        spaceHairline.isHidden = !showsSpaces || !spacesUp.isHidden
        guard active, let region = spaceRegion.region else { return }
        let area = spaceRegion.convert(region.frame, to: self)
        let height = Self.scrollButtonHeight
        let width = FabricMetric.railSpacePitch
        let x = (area.midX - width / 2).rounded()
        spacesUp.frame = CGRect(x: x, y: spaceRegion.frame.minY - height, width: width, height: height)
        spacesDown.frame = CGRect(x: x, y: area.maxY, width: width, height: height)
    }

    @objc private func scrollSpaces(_ sender: IconButton) {
        guard showsSpaces, !isLocked, !sender.isHidden else { return }
        spaceTiles?.wheel(scrollingDeltaY: sender === spacesUp ? 1 : -1)
    }

    /// `tab`'s whole item, its tile and label, which a peek card stands beside.
    package func item(of tab: RailTab) -> NSView? {
        RailTab.allCases.firstIndex(of: tab).map { tabReaches[$0] }
    }

    /// Whether the chosen tab is lit: Slack's rail lights none while its search page covers the list.
    package var litsChosenTab = true {
        didSet { if litsChosenTab != oldValue { choose(chosenTab) } }
    }

    /// Marks `tab` chosen, or no tab.
    package func choose(_ tab: RailTab?) {
        chosenTab = tab
        let lit = litsChosenTab ? tab : nil
        for (tile, candidate) in zip(tabTiles, RailTab.allCases) {
            tile.isChosen = candidate == lit
            tile.setVoiceOverValue(candidate == lit)
        }
    }

    /// Places the fixed controls, the native labels and the space viewport in the shared rail column.
    override package func layout() {
        super.layout()
        column.place(
            in: bounds, account: accountTile, tabs: tabTiles, captions: tabLabels,
            create: createTile, avatar: profileTile, rule: spaceHairline, spaces: spaceRegion,
            update: updateTile.isHidden ? nil : updateTile)
        placeSpaceButtons()
        for (reach, (tile, label)) in zip(tabReaches, zip(tabTiles, tabLabels)) {
            // The whole item, the rail's full width from the tile's top to the label's foot: the word, the gap between
            // icon and word and the space beside the word are one target with one hover (the owner's report 15; the
            // word's own frame left the item's ends dead).
            let item = tile.frame.union(label.frame)
            reach.frame = CGRect(x: bounds.minX, y: item.minY, width: bounds.width, height: item.height)
            tile.labelReach = tile.convert(reach.frame, from: self)
            tile.hover.extend(over: reach.bounds, in: reach)
        }
        refreshColours()
    }


    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The kit receives the current rail caption role in this appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = FabricColor.color(.theme(.railLabel), contrast: contrast)
            column.paint(captions: tabLabels, rule: spaceHairline, ink: ink)
            let arrows = IconButtonColours(ink: ink, hover: FabricColor.color(.theme(.railTileHover), contrast: contrast),
                                           pressed: FabricColor.color(.theme(.railTileSelected), contrast: contrast))
            spacesUp.colours = arrows
            spacesDown.colours = arrows
        }
    }

    /// The tab labels' colours as drawn, in the tabs' order (tests read them back).
    package var tabLabelColours: [NSColor?] {
        tabLabels.map(\.textColor)
    }

    /// While the window shows the page of a store that cannot open, the rail shows only the account tile, so another
    /// account can be chosen ([S31], DESIGN.md 3.3.5).
    package var showsOnlyTheAccount = false {
        didSet {
            guard showsOnlyTheAccount != oldValue else {
                return
            }
            applyAccountOnly()
        }
    }

    /// Hides every tile but the account's, with the labels and the spaces, while the rail shows only the account.
    private func applyAccountOnly() {
        updateTile.suppressed = showsOnlyTheAccount || isLocked
        for part in tabTiles + tabLabels + [createTile, profileTile] as [NSView] {
            part.isHidden = showsOnlyTheAccount
        }
        needsLayout = true
        spaceRegionChanged()
    }

    /// While the account is locked the tabs and + take no clicks and are drawn disabled; the account tile still switches
    /// accounts (3.3.4, 3.20.6).
    package var isLocked = false {
        didSet {
            applyLock()
        }
    }

    /// The opacity the tabs, their labels and + are drawn at while the account is locked: the system's disabled look.
    package static let lockedAlpha: CGFloat = 0.42

    /// Enables the tabs and + unless the account is locked, and draws them disabled with no count while it is.
    private func applyLock() {
        updateTile.suppressed = showsOnlyTheAccount || isLocked
        (tabTiles + [createTile]).forEach { $0.isEnabled = !isLocked }
        spacesUp.isEnabled = !isLocked
        spacesDown.isEnabled = !isLocked
        tabTiles.forEach { $0.hidesMarks = isLocked }
        for part in tabTiles + tabLabels + [createTile] as [NSView] {
            part.alphaValue = isLocked ? Self.lockedAlpha : 1
        }
    }

    /// A tab tile was clicked.
    @objc private func tabClicked(_ sender: RailTileButton) {
        guard case .tab(let tab) = sender.kind else {
            return
        }
        onTab(tab)
    }

    /// Opens the account menu under the account tile, leading edges aligned.
    @objc private func accountClicked(_ sender: RailTileButton) {
        Self.open(accountMenu(), from: sender, placement: .belowLeading)
    }

    /// Opens the Create menu beside the + circle as Slack opens its own: 15 pt clear of it, top edges aligned unless the
    /// card must rise to end 10 pt above the window's bottom.
    @objc private func createClicked(_ sender: RailTileButton) {
        Self.open(createMenu(), from: sender, placement: .besideRail)
    }

    /// Opens the profile menu beside the own avatar, bottom edges aligned where it does not fit below its top.
    @objc private func profileClicked(_ sender: RailTileButton) {
        Self.open(profileMenu(), from: sender, placement: .besideAvatar)
    }

    /// Shows `menu` as Slack's opaque menu card from `tile`, the tile showing its open menu until the card closes (A67:
    /// the system's glass menu let the sidebar's names and banners show through its rows).
    static func open(_ menu: NSMenu?, from tile: RailTileButton, placement: MenuCard.Placement) {
        guard let menu else {
            return
        }
        let card = MenuCard.show(menu, from: tile, placement: placement) { [weak tile] _ in
            tile?.isMenuOpen = false
        }
        tile.isMenuOpen = card != nil
    }
}

/// A rail tab's whole item, its tile, the gap under it and its label (the owner's report 15 of 2026-11-22: only the icon
/// reacted to a click): it lies over them, draws nothing and is no element for assistive applications, and a click in it
/// reaches the tab's tile, which tracks the click over the item (`RailTileButton.labelReach`); the tile's hover tracks
/// the pointer over it (`PointerHover.extend(over:in:)`).
final class RailTabReach: ControlClickReach {
    /// The tab's tile, which takes the item's clicks.
    var tile: RailTileButton? {
        get { control as? RailTileButton }
        set { control = newValue }
    }
    /// Called as the pointer comes onto the item and leaves it.
    var onHover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?

    /// Tracks the pointer over the item's bounds.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    /// The pointer came onto the item.
    override func mouseEntered(with event: NSEvent) {
        onHover(true)
    }

    /// The pointer left the item.
    override func mouseExited(with event: NSEvent) {
        onHover(false)
    }
}
