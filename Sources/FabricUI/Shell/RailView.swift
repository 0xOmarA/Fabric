package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The rail's three views of the list (DESIGN.md 3.3.4, 3.5.1).
nonisolated package enum RailTab: Sendable, Hashable, CaseIterable {
    /// Every conversation of the scope.
    case home
    /// Direct messages.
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
        case (.mentions, false): FabricSymbol.image(SymbolUse(.atCircle, 17))
        case (.mentions, true): FabricSymbol.image(SymbolUse(.atCircleFill, 17))
        }
    }

    /// The label under the tile, which VoiceOver reads for the tab and announces when the list's view changes to it.
    package var label: String {
        switch self {
        case .home: L10n.railHome()
        case .directMessages: L10n.railDirectMessages()
        case .mentions: L10n.railMentions()
        }
    }
}

/// What a rail tile is (C31's five kinds).
nonisolated package enum RailTileKind: Sendable, Hashable {
    /// Home, DMs or Mentions.
    case tab(RailTab)
    /// The window's account.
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
    /// The user ID, the account tile's tooltip.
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
    /// What the tile is.
    package let kind: RailTileKind
    /// The hover, by the rule of `receivesClick(at:)`, active while the app is (C31's hover looks).
    package let hover = PointerHover(activity: .activeInActiveApp)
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
            if case .space = kind {
                setVoiceOverValue(isChosen)
            }
            refresh()
        }
    }
    /// Whether the tile draws the chosen look now, read from what its layers paint (tests and diagnostics): a tab tile's
    /// `railTileSelected` square, a space tile's `railTileSelected` plate. A tab tile pressed draws the same square and
    /// reads as drawing it, as a person and the real-app row see it: a press left on after its click counts.
    package var drawsChosen: Bool {
        var selected: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            selected = roleColour(.railTileSelected).cgColor
        }
        switch kind {
        case .tab: return layer?.backgroundColor == selected
        case .space: return ring.fillColor == selected
        case .account, .create, .profile: return false
        }
    }
    /// The own avatar.
    private let avatar: AvatarView?
    /// A space tile's face: its photo, or the flat grey under its initials until a photo arrives.
    private let face = CALayer()
    /// What a space tile shows (tests read it back).
    package private(set) var spaceFace = SpaceTileFace.none
    /// The account tile's letter, or a space tile's initials.
    private let letter = NSTextField(labelWithString: "")
    /// The chosen space's ring, its inner edge 2 pt outside the tile.
    private let ring = CAShapeLayer()
    /// `railTileHover` over the tile: the + circle's hover and a space tile's press (C31).
    private let cover = CAShapeLayer()
    /// The ring of keyboard focus: 2 pt in `railGlyph` along the tile's shape, its inner edge 2 pt outside it, in place
    /// of the system's accent ring, which gives 1.84:1 on the light field (3.32.5).
    private let focusRing = CAShapeLayer()
    /// The + circle's plus, which turns 45 degrees into a close mark while the create menu shows.
    private let plus = CALayer()
    /// A space tile's unread dot, Slack's workspace dot over its top trailing corner.
    private let markDot = CAShapeLayer()
    /// A space tile's mention count, at its top trailing corner.
    private var markPill: CountPillView?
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

    /// A tile of `kind`.
    package init(kind: RailTileKind) {
        self.kind = kind
        switch kind {
        case .profile: avatar = AvatarView(side: FabricMetric[.railTile], surface: .field)
        case .tab, .account, .create, .space: avatar = nil
        }
        let side = Self.side(of: kind)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = Self.radius(of: kind)
        layer?.cornerCurve = kind == .create ? .circular : .continuous
        layer?.masksToBounds = false
        if let avatar {
            avatar.frame = bounds
            addSubview(avatar)
        }
        if case .space = kind {
            face.frame = bounds
            face.cornerRadius = Self.radius(of: kind)
            face.cornerCurve = .continuous
            face.masksToBounds = true
            face.contentsGravity = .resizeAspectFill
            layer?.addSublayer(face)
        }
        switch kind {
        case .account, .space:
            letter.font = FabricFont.font(.accountTileInitial)
            letter.alignment = .center
            letter.textColor = FabricColor.color(.accountTileText)
            letter.hideFromVoiceOver()
            addSubview(letter)
        case .tab, .create, .profile:
            break
        }
        ring.fillColor = nil
        ring.lineWidth = 2
        if case .space = kind {
            // The chosen space's plate lies under the tile's face, as a chosen tab's fill lies under its glyph.
            layer?.insertSublayer(ring, at: 0)
        } else {
            layer?.addSublayer(ring)
        }
        markDot.isHidden = true
        layer?.addSublayer(markDot)
        cover.isHidden = true
        layer?.addSublayer(cover)
        if case .create = kind {
            plus.contentsGravity = .center
            layer?.addSublayer(plus)
        }
        focusRing.fillColor = nil
        focusRing.lineWidth = Self.focusRingWidth
        focusRing.isHidden = true
        layer?.addSublayer(focusRing)
        // The tile draws its own ring (3.32.5), so AppKit's accent ring must not draw as well.
        focusRingType = .none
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

    /// The focus ring's width (3.32.5: Fabric's own rings are 2 pt).
    static let focusRingWidth: CGFloat = 2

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
    }

    /// A click: AppKit tracks it until the tile is released, then the press is whatever the cell's highlight is now, so
    /// no route AppKit ends the press by leaves the tile drawing the pressed (chosen) fill (row K13, 2026-11-17).
    override package func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        pressChanged(cell?.isHighlighted ?? false)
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
        guard case .create = kind else {
            return
        }
        let angle: CGFloat = isMenuOpen ? -.pi / 4 : 0
        let from = plus.affineTransform()
        plus.removeAnimation(forKey: Self.turnKey)
        plus.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        guard motion == .standard else {
            return
        }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = atan2(from.b, from.a)
        turn.toValue = angle
        turn.duration = MotionToken.quick.seconds
        turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        plus.add(turn, forKey: Self.turnKey)
    }

    /// The key of the plus's turn.
    static let turnKey = "turn"

    /// The plus's turn while it runs (tests read it), nil once it ended or under Reduce Motion.
    package var plusTurn: CAAnimation? {
        plus.animation(forKey: Self.turnKey)
    }

    /// The plus's angle in radians, 0 at rest (tests read it).
    package var plusAngle: CGFloat {
        let transform = plus.affineTransform()
        return atan2(transform.b, transform.a)
    }

    /// The cover's fill as drawn, nil while it shows nothing (tests read it).
    package var coverFill: CGColor? {
        cover.isHidden ? nil : cover.fillColor
    }

    /// The ring around the tile as drawn: the account tile's and own avatar's hover ring, nil while it shows nothing
    /// (tests read it).
    package var ringStroke: CGColor? {
        ring.strokeColor
    }

    /// The keyboard focus ring as drawn: its colour and outline, nil while hidden (tests read it).
    package var drawnFocusRing: (colour: CGColor?, bounds: CGRect)? {
        guard !focusRing.isHidden, let path = focusRing.path else {
            return nil
        }
        let outer = path.boundingBoxOfPath.insetBy(dx: -focusRing.lineWidth / 2, dy: -focusRing.lineWidth / 2)
        return (focusRing.strokeColor, outer)
    }

    /// Shows the account's letter and tooltip.
    package func show(account: RailAccount) {
        letter.stringValue = account.serverInitial
        toolTip = account.user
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
        toolTip = nil
        setVoiceOverLabel(nil)
        needsLayout = true
    }

    /// The side of a tile of `kind`: `railSpaceTile` for a space (Slack's workspace switcher's 36 pt), `railTile` (36)
    /// for every other tile.
    package static func side(of kind: RailTileKind) -> CGFloat {
        if case .space = kind {
            return FabricMetric[.railSpaceTile]
        }
        return FabricMetric[.railTile]
    }

    /// The corner radius of a tile of `kind`: 8 for a space, a circle for the +, 10 for every other tile.
    package static func radius(of kind: RailTileKind) -> CGFloat {
        switch kind {
        case .space: FabricMetric[.railSpaceTileRadius]
        case .create: FabricMetric[.railTile] / 2
        case .tab, .account, .profile: FabricMetric[.railTileRadius]
        }
    }

    /// What the own avatar tile's avatar shows; nil on every other tile (tests read it).
    package var avatarContent: AvatarContent? {
        avatar?.content
    }

    /// Shows the user's avatar.
    package func show(avatar content: AvatarContent, label: String) {
        avatar?.show(content)
        toolTip = label
        setVoiceOverLabel(label)
    }

    /// Shows the own avatar's presence dot (C29), or none.
    package func show(presence: PresenceMark?) {
        avatar?.mark = presence.map(AvatarMark.presence) ?? .none
    }

    /// The presence dot the own avatar shows.
    package var presence: PresenceMark? {
        if case .presence(let mark) = avatar?.mark {
            return mark
        }
        return nil
    }

    /// Shows a space's initials (Slack's workspace initials of `name`) on the flat grey tile, named `label`.
    package func show(space: RoomId, name: String, label: String, locale: Locale) {
        let initials = SpaceTileInitials.face(name: name, roomID: space.rawValue, locale: locale)
        spaceFace = .initials(initials)
        face.contents = nil
        letter.stringValue = initials.text
        letter.font = Self.initialsFont(initials)
        letter.isHidden = false
        toolTip = label
        spaceName = label
        applyMark()
        refresh()
        needsLayout = true
    }

    /// A space tile's flat fill as drawn: `accountTile` under its initials, nil under a photo (tests read it back).
    package var faceFill: CGColor? {
        face.backgroundColor
    }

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
        face.contents = photo
        letter.isHidden = true
        refresh()
    }

    /// The initials' type on a space tile: the account tile's 20 pt Heavy for one letter or an emoji, 15 pt for two,
    /// 12 pt for three, so a space's initials always sit inside the 36 pt tile as Slack's workspace initials do.
    static func initialsFont(_ face: MonogramFace) -> NSFont {
        switch face.text.count {
        case ...1: FabricFont.font(.accountTileInitial)
        case 2: FabricFont.font(size: 15, weight: .heavy, design: .standard)
        default: FabricFont.font(size: 12, weight: .heavy, design: .standard)
        }
    }

    /// The unread dot's diameter on a space tile: Slack's switcher dot (shell/020, 14 px at 2x).
    package static let spaceDot: CGFloat = 7
    /// How far the dot's centre lies outside the tile's trailing edge and above its top (shell/020).
    package static let spaceDotOffset = CGPoint(x: 1.25, y: 1.75)

    /// The unread dot's frame on a space tile, in the tile's coordinates (tests read it back): its centre just outside
    /// the top trailing corner, beyond the rounded corner, as Slack's; nil while the tile shows no dot.
    package var markDotFrame: CGRect? {
        guard case .dot = spaceMark else {
            return nil
        }
        let centre = CGPoint(x: bounds.maxX + Self.spaceDotOffset.x, y: isFlipped ? bounds.minY - Self.spaceDotOffset.y : bounds.maxY + Self.spaceDotOffset.y)
        return CGRect(x: centre.x - Self.spaceDot / 2, y: centre.y - Self.spaceDot / 2, width: Self.spaceDot, height: Self.spaceDot)
    }

    /// The mention count drawn on a space tile, nil without one (tests read it back).
    package var markCount: Int? {
        guard let markPill, !markPill.isHidden else {
            return nil
        }
        return markPill.count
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
        switch spaceMark {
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
        guard tabCount > 0 else {
            markPill?.isHidden = true
            setVoiceOverLabel(tab.label)
            needsLayout = true
            refresh()
            return
        }
        if markPill == nil {
            let pill = CountPillView(style: .rail, count: tabCount, contrast: contrast)
            addSubview(pill)
            markPill = pill
        }
        markPill?.show(.count(tabCount))
        markPill?.isHidden = false
        setVoiceOverLabel([tab.label, L10n.a11yMentionCount(count: tabCount)].joined(separator: ", "))
        needsLayout = true
        refresh()
    }

    /// Lays out the letter and the chosen space's plate: the chosen tab's 36 pt `railTileSelected` square centred behind
    /// the 32 pt tile.
    override package func layout() {
        super.layout()
        if let markDotFrame {
            markDot.frame = bounds
            markDot.path = Shapes.ellipse(markDotFrame)
        }
        if let markPill, !markPill.isHidden {
            // The count's centre 2 pt inside the tile's top trailing corner on each axis (C29).
            let size = markPill.fittingSize
            let top = isFlipped ? bounds.minY + 2 - size.height / 2 : bounds.maxY - 2 - size.height / 2
            markPill.frame = CGRect(x: bounds.maxX - 2 - size.width / 2, y: top, width: size.width, height: size.height).integral
        }
        letter.sizeToFit()
        letter.frame = CGRect(x: 0, y: ((bounds.height - letter.frame.height) / 2).rounded(), width: bounds.width, height: letter.frame.height)
        face.frame = bounds
        cover.frame = bounds
        cover.path = Self.shape(of: kind, in: bounds)
        plus.bounds = bounds
        plus.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // The focus ring along the tile's shape, its inner edge 2 pt outside the tile and concentric with it.
        let focusOutset = 2 + Self.focusRingWidth / 2
        focusRing.frame = bounds
        focusRing.path = Self.shape(of: kind, in: bounds.insetBy(dx: -focusOutset, dy: -focusOutset), outset: focusOutset)
        if case .space = kind {
            // The chosen space's plate: the chosen tab's `railTileSelected` square, `railTile` (36 pt) and its radius,
            // centred behind the 32 pt tile.
            let outset = (FabricMetric[.railTile] - FabricMetric[.railSpaceTile]) / 2
            ring.lineWidth = 0
            ring.path = Shapes.roundedRect(bounds.insetBy(dx: -outset, dy: -outset), radius: Self.radius(of: .tab(.home)))
        } else {
            let width = FabricMetric[.railRing]
            let outset = 2 + width / 2
            ring.lineWidth = width
            ring.path = Shapes.roundedRect(bounds.insetBy(dx: -outset, dy: -outset), radius: FabricMetric[.railRingRadius] - width / 2)
        }
    }

    /// The outline of a tile of `kind` filling `rect`, its corners grown by `outset` so an outline drawn around a tile
    /// stays concentric with it: the + circle's circle, every other tile's rounded square.
    static func shape(of kind: RailTileKind, in rect: CGRect, outset: CGFloat = 0) -> CGPath {
        switch kind {
        case .create: Shapes.ellipse(rect)
        case .tab, .account, .space, .profile: Shapes.roundedRect(rect, radius: radius(of: kind) + outset)
        }
    }

    /// The chosen space's plate as laid out, in the tile's coordinates (tests read it back): nil while not chosen.
    package var plateBounds: CGRect? {
        guard ring.fillColor != nil else {
            return nil
        }
        return ring.path?.boundingBoxOfPath
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// The colour of the theme's `role` at the tile's contrast.
    private func roleColour(_ role: ThemeColourRole) -> NSColor {
        FabricColor.color(.theme(role), contrast: contrast)
    }

    /// The fill, glyph and ring of the tile's kind and state, resolved in the tile's appearance and contrast.
    private func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch kind {
            case .tab(let tab):
                image = tab.glyph(selected: isChosen)
                contentTintColor = roleColour(.railGlyph)
                // C31's table: selected and pressed `railTileSelected`, hover `railTileHover`, none at rest.
                let fill: ThemeColourRole? = isChosen || isPressed ? .railTileSelected : isHovered ? .railTileHover : nil
                layer?.backgroundColor = fill.map { roleColour($0).cgColor }
                ring.strokeColor = nil
            case .account:
                image = nil
                layer?.backgroundColor = roleColour(.accountTile).cgColor
                letter.textColor = roleColour(.accountTileText)
                // Hover, and while its menu is open: a 2 pt `railTileHover` ring 2 pt outside the tile (C31).
                ring.strokeColor = isHovered || isMenuOpen ? roleColour(.railTileHover).cgColor : nil
            case .space:
                image = nil
                layer?.backgroundColor = nil
                face.backgroundColor = spaceFace == .photo ? nil : roleColour(.accountTile).cgColor
                letter.textColor = roleColour(.accountTileText)
                ring.strokeColor = nil
                ring.fillColor = isChosen ? roleColour(.railTileSelected).cgColor : nil
                markDot.fillColor = roleColour(.railDot).cgColor
                markDot.isHidden = markDotFrame == nil
            case .create:
                // The plus is a layer of its own, so it can turn while the circle stays (`turnPlus()`).
                image = nil
                plus.contents = Self.tinted(FabricSymbol.image(SymbolUse(.plus, 16)), roleColour(.railGlyph))
                plus.contentsScale = layer?.contentsScale ?? 2
                layer?.backgroundColor = roleColour(.railCreateFill).cgColor
                ring.strokeColor = nil
            case .profile:
                image = nil
                layer?.backgroundColor = nil
                // Hover, and while its menu is open: the account tile's ring (C31).
                ring.strokeColor = isHovered || isMenuOpen ? roleColour(.railTileHover).cgColor : nil
            }
            // `railTileHover` over the tile: the + circle's hover, a space tile's press (C31).
            let covered: Bool
            switch kind {
            case .create: covered = isHovered
            case .space: covered = isPressed
            case .tab, .account, .profile: covered = false
            }
            cover.fillColor = roleColour(.railTileHover).cgColor
            cover.isHidden = !covered
            focusRing.strokeColor = roleColour(.railGlyph).cgColor
            focusRing.isHidden = !showsFocusRing
        }
        applySelectedEdge()
    }

    /// `image`, a template symbol, drawn in `colour`, for a layer's contents.
    private static func tinted(_ image: NSImage?, _ colour: NSColor) -> NSImage? {
        guard let image else {
            return nil
        }
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    /// The selected tab tile's 1 pt inner edge under Increase Contrast (C31: `railTileSelected` and a 1 pt `railGlyph`
    /// inner edge): the theme's `railTileSelectedEdge`, which draws only in the increased-contrast appearances and
    /// takes `railGlyph`'s value there. No other tile, and no tile at standard contrast, has an edge.
    private func applySelectedEdge() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        guard case .tab = kind, isChosen, FabricTheme.current.colour(.railTileSelectedEdge).value(in: appearance) != nil else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            return
        }
        layer?.borderWidth = 1
        layer?.borderColor = FabricColor.resolved(ThemeColourRole.railTileSelectedEdge, in: appearance).color.cgColor
    }
}

/// What a space tile shows.
package enum SpaceTileFace: Equatable {
    /// Nothing yet.
    case none
    /// These initials in `accountTileText` on the flat `accountTile` grey.
    case initials(MonogramFace)
    /// The space's photo.
    case photo
}

/// Slack's workspace initials for a space tile: the first letter of the name's first two words ("Fabric Design" reads
/// "FD", "Research" "R"), uppercased in the locale; a word that is a number gives all its digits, up to two, so
/// "Space 4", "Space 10" and "Space 11" read "S4", "S10" and "S11" and neighbouring tiles never read alike; an emoji the
/// name starts with alone; a name with no letter or digit takes C28's room rule.
nonisolated package enum SpaceTileInitials {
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
}

/// The rail (DESIGN.md 3.3.4, C31; the owner's word of 2026-11-13: one column, not two): the 72 pt column on the field
/// from the band to the window's bottom, with no background of its own: the account tile, the Home, DMs and Mentions
/// tabs with their labels, then, while the account has spaces, a 24 pt hairline and the space region, whose tiles
/// scroll under the fixed tabs, then the + circle and the own avatar, every tile centred on x 36. Nothing lies left of
/// the rail.
///
/// ```swift
/// let rail = RailView()
/// rail.attach(field: field, options: options)
/// rail.show(account: RailAccount(user: "@noor:example.org", server: "example.org", displayName: "Noor", locale: .current))
/// rail.showSpaces(spaces)
/// rail.onTab = { tab in list.show(tab) }
/// ```
package final class RailView: NSView {
    /// The account tile.
    package let accountTile = RailTileButton(kind: .account)
    /// The tab tiles, in order.
    package let tabTiles: [RailTileButton] = RailTab.allCases.map { RailTileButton(kind: .tab($0)) }
    /// The Mentions tab's tile, which shows the account's rooms with a highlight (3.5.3).
    package var mentionsTile: RailTileButton? {
        tabTiles.first { $0.kind == .tab(.mentions) }
    }
    /// The tab labels, in the tiles' order.
    private let tabLabels: [NSTextField] = RailTab.allCases.map { NSTextField(labelWithString: $0.label) }
    /// The space region under the tabs, holding the space tiles, which scroll under the fixed tabs.
    package let spaceRegion = RailSpaceRegion()
    /// The 24 pt hairline between Mentions and the first space, shown while the account has spaces.
    package let spaceHairline = NSView()
    /// The + circle.
    package let createTile = RailTileButton(kind: .create)
    /// The own avatar.
    package let profileTile = RailTileButton(kind: .profile)
    /// The field drawn over the space region's top edge while tiles are scrolled past it.
    package var topFade: RailEdgeFade {
        spaceRegion.topFade
    }
    /// The field drawn over the space region's bottom edge while tiles overflow it.
    package var bottomFade: RailEdgeFade {
        spaceRegion.bottomFade
    }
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
        super.init(frame: CGRect(x: 0, y: 0, width: FabricMetric[.railWidth], height: 600))
        identifier = ShellIdentifier.rail
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.railNavigation())
        accountTile.target = self
        accountTile.action = #selector(accountClicked(_:))
        addSubview(accountTile)
        for (tile, label) in zip(tabTiles, tabLabels) {
            tile.target = self
            tile.action = #selector(tabClicked(_:))
            tile.toolTip = label.stringValue
            tile.setVoiceOverLabel(label.stringValue)
            tile.setVoiceOverRole(.radioButton)
            label.font = FabricFont.font(.railLabel)
            label.alignment = .center
            label.textColor = FabricColor.color(.railLabel)
            label.hideFromVoiceOver()
            addSubview(tile)
            addSubview(label)
        }
        spaceHairline.wantsLayer = true
        spaceHairline.setAccessibilityElement(false)
        spaceHairline.isHidden = true
        addSubview(spaceHairline)
        spaceRegion.isHidden = true
        addSubview(spaceRegion)
        createTile.target = self
        createTile.action = #selector(createClicked(_:))
        createTile.toolTip = L10n.railCreate()
        createTile.setVoiceOverLabel(L10n.railCreate())
        addSubview(createTile)
        profileTile.target = self
        profileTile.action = #selector(profileClicked(_:))
        addSubview(profileTile)
        choose(.home)
    }

    /// The tab group VoiceOver reads the tabs in, named "Views" (DESIGN.md 3.32.2).
    private lazy var views = VoiceOverGroup(role: .tabGroup, label: L10n.a11yRailViews(), host: self, members: tabTiles)

    /// The rail's elements, with the tabs inside their tab group.
    override package func accessibilityChildren() -> [Any]? {
        views.gather(super.accessibilityChildren())
    }

    /// Draws the space region's fades from `field`'s painter, redrawn when `options` change, and follows `options`'
    /// contrast in every tile and label.
    package func attach(field: FieldView, options: DisplayOptionsSource) {
        spaceRegion.attach(field: field, options: options)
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

    /// Rails are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Cancels the display options' observation.
    isolated deinit {
        optionsRegistration?.cancel()
    }

    /// Gives every tile, the hosted space tiles included, the rail's contrast, and colours the labels again.
    private func applyContrast() {
        for tile in [accountTile, createTile, profileTile] + tabTiles {
            tile.contrast = contrast
        }
        spaceTiles?.contrast = contrast
        refreshColours()
    }

    /// The rail's coordinates run from its top, as 3.3.4 states its places.
    override package var isFlipped: Bool {
        true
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
        spaceRegion.contentHeight = { [weak spaces] in spaces?.contentHeight }
        spaces.tilesChanged = { [weak self] in
            self?.spaceRegion.needsLayout = true
        }
    }

    /// Hosts `region`, the session's space tiles, in the space region under the tabs, sized to whole tile pitches so no
    /// tile is cut at rest. A scrolling region fades its clipped edges over the half gap between tiles (3.3.4).
    package func showSpaces(_ region: NSView?) {
        spaceTiles = nil
        spaceRegion.show(region)
        spaceRegionChanged()
    }

    /// Shows a fade over each edge of the space region that clips tiles.
    package func placeFades() {
        spaceRegion.placeFades()
    }

    /// The spaces came or went: the hairline and the region show while there are spaces, laid out again.
    private func spaceRegionChanged() {
        spaceHairline.isHidden = !showsSpaces
        spaceRegion.isHidden = !showsSpaces
        needsLayout = true
    }


    /// Marks `tab` chosen, or no tab.
    package func choose(_ tab: RailTab?) {
        chosenTab = tab
        for (tile, candidate) in zip(tabTiles, RailTab.allCases) {
            tile.isChosen = candidate == tab
            tile.setVoiceOverValue(candidate == tab)
        }
    }

    /// Places every tile by 3.3.4's table, in the rail's coordinates (the band's foot is y 0).
    override package func layout() {
        super.layout()
        let tile = FabricMetric[.railTile]
        let x = (bounds.width - tile) / 2
        let accountTop = FabricMetric[.railAccountTop]
        accountTile.frame = CGRect(x: x, y: accountTop, width: tile, height: tile)
        let firstTab = accountTop + tile + FabricMetric[.railTabTop]
        for (index, (button, label)) in zip(tabTiles, tabLabels).enumerated() {
            let top = firstTab + CGFloat(index) * FabricMetric[.railTabPitch]
            button.frame = CGRect(x: x, y: top, width: tile, height: tile)
            label.sizeToFit()
            label.frame = CGRect(x: 0, y: top + tile + FabricMetric[.railLabelGap], width: bounds.width, height: label.frame.height)
        }
        let createTop = bounds.height - FabricMetric[.railCreateFromBottom]
        createTile.frame = CGRect(x: x, y: createTop, width: tile, height: tile)
        // The hairline 12 pt under Mentions' label, the region from just under it down to `railSpaceFade` above +.
        let labelsBottom = tabLabels.last.map(\.frame.maxY) ?? firstTab
        let hairlineTop = (labelsBottom + Self.hairlineGap).rounded()
        spaceHairline.frame = CGRect(x: ((bounds.width - Self.hairlineWidth) / 2).rounded(), y: hairlineTop, width: Self.hairlineWidth, height: 1)
        let regionTop = hairlineTop + 1
        spaceRegion.frame = CGRect(x: 0, y: regionTop, width: bounds.width, height: max(createTop - FabricMetric[.railSpaceFade] - regionTop, 0))
        let avatarTop = bounds.height - FabricMetric[.railAvatarFromBottom]
        profileTile.frame = CGRect(x: x, y: avatarTop, width: tile, height: tile)
        refreshColours()
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The labels' and the hairline's colours in the rail's appearance and contrast.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for label in tabLabels {
                label.textColor = FabricColor.color(.theme(.railLabel), contrast: contrast)
            }
            spaceHairline.layer?.backgroundColor = FabricColor.color(.theme(.railLabel), contrast: contrast).withAlphaComponent(Self.hairlineAlpha).cgColor
        }
    }

    /// Mentions' label to the hairline.
    package static let hairlineGap: CGFloat = 12
    /// The hairline's width.
    package static let hairlineWidth: CGFloat = 24
    /// The hairline's strength: the rail's label colour, quietened.
    static let hairlineAlpha: CGFloat = 0.25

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

    /// Enables the tabs and + unless the account is locked, and draws them disabled while it is.
    private func applyLock() {
        (tabTiles + [createTile]).forEach { $0.isEnabled = !isLocked }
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
        Self.open(accountMenu(), from: sender, at: CGPoint(x: 0, y: sender.bounds.maxY + 4))
    }

    /// Opens the create menu beside the + circle, top edges aligned.
    @objc private func createClicked(_ sender: RailTileButton) {
        Self.open(createMenu(), from: sender, at: CGPoint(x: sender.bounds.maxX + 4, y: 0))
    }

    /// Opens the profile menu beside the own avatar, bottom edges aligned.
    @objc private func profileClicked(_ sender: RailTileButton) {
        Self.open(profileMenu(), from: sender, at: CGPoint(x: sender.bounds.maxX + 4, y: sender.bounds.maxY))
    }

    /// Pops `menu` up at `point` in `tile`, the tile showing its open menu while it does: `popUp` returns once the menu
    /// closed.
    static func open(_ menu: NSMenu?, from tile: RailTileButton, at point: CGPoint) {
        guard let menu else {
            return
        }
        tile.isMenuOpen = true
        menu.popUp(positioning: nil, at: point, in: tile)
        tile.isMenuOpen = false
    }
}

/// The rail's space region (DESIGN.md 3.3.4, C31; the owner's word of 2026-11-13): the rail's width, from just under
/// the hairline below Mentions down to `railSpaceFade` above the + circle, with no background of its own, holding the
/// space tiles: 32 pt tiles centred in it on a 44 pt pitch, in whole pitches, scrolling under the fixed tabs, their
/// clipped edges faded while they scroll.
package final class RailSpaceRegion: NSView {
    /// The space region, once a session shows its spaces.
    package private(set) var region: NSView?
    /// The field drawn over the region's top edge while tiles are scrolled past it.
    package let topFade = RailEdgeFade(edge: .top)
    /// The field drawn over the region's bottom edge while tiles overflow it.
    package let bottomFade = RailEdgeFade(edge: .bottom)
    /// The observation of the region's scrolling.
    private var scrolls: NotificationObservation?

    /// An empty region.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: FabricMetric[.railWidth], height: 600))
        identifier = ShellIdentifier.spaceRegion
        wantsLayer = true
        setAccessibilityElement(false)
        for fade in [topFade, bottomFade] {
            fade.isHidden = true
            addSubview(fade)
        }
    }

    /// Regions are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the rail's.
    override package var isFlipped: Bool {
        true
    }

    /// Draws the fades from `field`'s painter, redrawn when `options` change.
    func attach(field: FieldView, options: DisplayOptionsSource) {
        for fade in [topFade, bottomFade] {
            fade.attach(field: field, options: options)
        }
    }

    /// Hosts `region` below the fades.
    func show(_ region: NSView?) {
        scrolls = nil
        self.region?.removeFromSuperview()
        self.region = region
        if let region {
            addSubview(region, positioned: .below, relativeTo: topFade)
        }
        if let scroll = region as? NSScrollView {
            scroll.contentView.postsBoundsChangedNotifications = true
            scrolls = NotificationObservation(
                center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
            ) { [weak self] in
                self?.placeFades()
            }
        }
        needsLayout = true
    }

    /// Frames the region in whole pitches and places the fades.
    override package func layout() {
        super.layout()
        let span = RailSpaceLayout.region(columnHeight: bounds.height, contentHeight: contentHeight() ?? documentHeight)
        region?.frame = CGRect(x: 0, y: span.lowerBound, width: bounds.width, height: span.upperBound - span.lowerBound)
        region?.layoutSubtreeIfNeeded()
        placeFades()
    }

    /// How tall the tiles stand, all of them: the hosted spaces' whole pitches; nil reads the region's document.
    package var contentHeight: () -> CGFloat? = { nil }

    /// The hosted scroll view's document height, the content of a region whose host gives none.
    private var documentHeight: CGFloat {
        (region as? NSScrollView)?.documentView?.frame.height ?? 0
    }

    /// Shows a fade over each edge of the region that clips tiles: the top once the tiles are scrolled, the bottom while
    /// tiles lie below the visible part.
    func placeFades() {
        guard let region, let scroll = region as? NSScrollView, let document = scroll.documentView, !region.isHidden else {
            topFade.isHidden = true
            bottomFade.isHidden = true
            return
        }
        let reach = RailSpaceLayout.fadeReach
        let visible = scroll.contentView.bounds
        topFade.frame = CGRect(x: region.frame.minX, y: region.frame.minY, width: region.frame.width, height: reach)
        bottomFade.frame = CGRect(x: region.frame.minX, y: region.frame.maxY - reach, width: region.frame.width, height: reach)
        topFade.isHidden = visible.minY <= 0.5
        bottomFade.isHidden = visible.maxY >= document.frame.height - 0.5
    }
}

/// Which edge of the rail's space region a fade covers.
nonisolated package enum RailFadeEdge: Sendable, Hashable {
    /// The top edge: the field at full strength at the top, clear 12 pt below.
    case top
    /// The bottom edge: clear at the top, the field at full strength at the region's foot.
    case bottom
}

/// The field drawn over one clipped edge of the rail's space region (DESIGN.md 3.3.4), faded from clear to full over
/// 12 pt, so a tile cut by the edge dissolves into the field rather than ending in a hard line. It draws the field from
/// the window's `FieldView` painter at its own place in the window, so it matches the field it lies on exactly; it is
/// no accessibility element and takes no clicks.
package final class RailEdgeFade: NSView {
    /// The edge covered.
    package let edge: RailFadeEdge
    /// The field whose painter draws.
    private weak var field: FieldView?
    /// The display-options registration.
    private var registration: DisplayOptionsRegistration?

    /// A fade over `edge`.
    package init(edge: RailFadeEdge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    /// Fades are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Cancels the observation.
    isolated deinit {
        registration?.cancel()
    }

    /// Top-left coordinates, as the field's.
    override package var isFlipped: Bool {
        true
    }

    /// Clicks go to the tiles under the fade.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Draws from `field`, again whenever `options` change.
    func attach(field: FieldView, options: DisplayOptionsSource) {
        self.field = field
        registration?.cancel()
        registration = options.observe { [weak self] _ in
            self?.needsDisplay = true
        }
        needsDisplay = true
    }

    /// A move or a size change redraws: the field under it is another part of the window.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// A move redraws too.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = newOrigin != frame.origin
        super.setFrameOrigin(newOrigin)
        if changed {
            needsDisplay = true
        }
    }

    /// An appearance change redraws.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The field at this place, kept by a gradient from clear at the inner side to full at the edge.
    override package func draw(_ dirtyRect: NSRect) {
        guard let field, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let place = convert(bounds, to: field)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.translateBy(x: -place.minX, y: -place.minY)
        field.painter.draw(in: context, rect: place)
        context.translateBy(x: place.minX, y: place.minY)
        context.setBlendMode(.destinationIn)
        let full = edge == .top ? CGPoint(x: 0, y: 0) : CGPoint(x: 0, y: bounds.height)
        let clear = edge == .top ? CGPoint(x: 0, y: bounds.height) : CGPoint(x: 0, y: 0)
        NSGradient(starting: .black, ending: .black.withAlphaComponent(0))?.draw(from: full, to: clear, options: [])
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
