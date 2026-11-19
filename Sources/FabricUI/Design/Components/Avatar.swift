package import AppKit
package import FabricCore
internal import FabricPresentation
package import FabricProtocol
package import Foundation

/// What an avatar shows (DESIGN.md C28).
nonisolated package enum AvatarContent: Sendable, Hashable {
    /// A person's or room's photo, already decoded and centre-cropped.
    case photo(CGImage)
    /// A person without a photo: Slack's default avatar, its colour pair from the user ID (`DefaultAvatarPalette`); the
    /// name never shows, so a rename changes nothing. Keyed by the user ID alone, typed, so no place can colour a person
    /// by a room ID, a name or a label (the owner's report of 2026-11-17: one person, two colours).
    case defaultAvatar(userID: UserId)
    /// A person not known yet (a direct conversation before its member is read): the neutral `skeleton` tile (C38), never
    /// a colour that changes a moment later.
    case personNotKnown
    /// A room or space without a photo: the hue from the room ID, the name's first letter.
    case roomMonogram(roomID: String, name: String?)

    /// Two photos are the same when they are the same image object.
    package static func == (lhs: AvatarContent, rhs: AvatarContent) -> Bool {
        switch (lhs, rhs) {
        case (.photo(let a), .photo(let b)): a === b
        case (.defaultAvatar(let a), .defaultAvatar(let b)): a == b
        case (.roomMonogram(let a, let b), .roomMonogram(let c, let d)): a == c && b == d
        case (.personNotKnown, .personNotKnown): true
        default: false
        }
    }

    /// Hashes the case and its identifying values.
    package func hash(into hasher: inout Hasher) {
        switch self {
        case .photo(let image): hasher.combine(ObjectIdentifier(image))
        case .defaultAvatar(let id): hasher.combine(0); hasher.combine(id)
        case .roomMonogram(let id, let name): hasher.combine(1); hasher.combine(id); hasher.combine(name)
        case .personNotKnown: hasher.combine(2)
        }
    }
}

/// What overlaps an avatar's bottom trailing corner. One case at a time: direct conversations carry presence, rooms
/// carry badges, and the two never share an avatar (`cornerBadgeAndPresenceNeverShareAnAvatar`).
nonisolated package enum AvatarMark: Sendable, Hashable {
    /// Nothing: presence offline or never received, no badge.
    case none
    /// The person's presence (C29).
    case presence(PresenceMark)
    /// A corner badge (C28).
    case badge(CornerBadge)
}

/// A presence mark's state (C29): `online` fills, `unavailable` rings; offline draws nothing.
nonisolated package enum PresenceMark: Sendable, Hashable, CaseIterable {
    /// `online`: a filled circle.
    case online
    /// `unavailable`: a ring of the same size.
    case away
}

/// Whose presence an avatar would show, and what Fabric knows of it (DESIGN.md C29's source rules).
nonisolated package enum PresenceSource: Sendable, Hashable {
    /// Another person, with the presence the runtime holds for them; nil while none was ever received (a server with
    /// presence off).
    case person(PresenceState?)
    /// The account's own avatar, with its presence and the Show When I'm Online setting.
    case ownAccount(PresenceState?, PresenceSharing)
    /// Any avatar shown to a guest account, which receives no presence (owner decision 13).
    case guestAccount
}

/// The Show When I'm Online setting, as the account's own avatar reads it.
nonisolated package enum PresenceSharing: Sendable, Hashable {
    /// Others see the account's presence, and so does its own avatar.
    case shown
    /// The account hides its presence; its own avatar shows none.
    case hidden
}

extension PresenceMark {
    /// The mark `source` draws (C29): `online` fills, `unavailable` rings; `offline`, presence never received, a state
    /// a later spec adds, the account's own avatar while it hides its presence, and every avatar a guest sees draw
    /// nothing and cut no hole.
    package init?(_ source: PresenceSource) {
        let state: PresenceState?
        switch source {
        case .person(let presence), .ownAccount(let presence, .shown): state = presence
        case .ownAccount(_, .hidden), .guestAccount: state = nil
        }
        switch state {
        case .online: self = .online
        case .unavailable: self = .away
        case .offline, .unknown, nil: return nil
        }
    }
}

/// Where an avatar's presence mark sits (C29).
nonisolated package enum PresencePlacement: Sendable, Hashable {
    /// Its centre 0.3 of its diameter inside the bottom trailing corner on each axis.
    case corner
    /// Slack's DM rows (owner-02, sidebar/036 and 056, measured on 20 pt avatars): its centre 1.5 pt inside the
    /// trailing edge and 4.5 pt above the bottom, so it hangs past the trailing edge and its foot sits on the
    /// avatar's.
    case sidebarRow

    /// The sidebar row's centre, from the trailing edge and from the bottom.
    package static let sidebarRowInset: (x: CGFloat, y: CGFloat) = (1.5, 4.5)
}

/// What a corner badge shows (C28).
nonisolated package enum CornerBadge: Sendable, Hashable {
    /// The server notices room's seal: `checkmark.seal.fill`, the seal in `accent`, the check white.
    case seal
    /// Another avatar: a room's space in standard rows, the account tile's second account.
    case avatar(AvatarContent)
}

/// The surface an avatar sits on, which picks the presence role (2.6.3, 2.6.5, 2.6.10) and decides what shows through
/// its cut-outs.
nonisolated package enum AvatarSurface: Sendable, Hashable, CaseIterable {
    /// A card, a hovered row on a card, a tint, a popover: `presenceOnline`.
    case card
    /// A list row on the pane or its hover pill: `listPresence`.
    case listPane
    /// The selected pill: `listPresenceOnSelected`.
    case listSelected
    /// The selected pill while the window is not key (`listSelectedInactive`, #6B456D in light and #3A2D3E in dark):
    /// the pane's `listPresence`, since the receded pill is dark in both modes and the near-white pill's darker green
    /// would fall to about 1.2:1 on it.
    case listSelectedInactive
    /// The field (the rail's own avatar): `presenceOnTheme`.
    case field

    /// The presence role on this surface.
    package var presenceRole: PaintRole {
        switch self {
        case .card: .fixed(.presenceOnline)
        case .listPane: .theme(.listPresence)
        case .listSelected: .theme(.listPresenceOnSelected)
        case .listSelectedInactive: .theme(.listPresence)
        case .field: .theme(.presenceOnTheme)
        }
    }

    /// The away ring's role on this surface: Slack's grey ring on a card (`presenceAway`); on the list pane the row's
    /// own text colour, as Slack rings a person who is not active in the sidebar's text colour (owner-02, sidebar/036,
    /// 056), never the active green; on the field the presence role.
    package var awayRole: PaintRole {
        switch self {
        case .card: .fixed(.presenceAway)
        case .listPane: .theme(.listText)
        case .listSelected: .theme(.listSelectedText)
        case .listSelectedInactive: .theme(.listSelectedInactiveText)
        case .field: presenceRole
        }
    }
}

/// A room's or space's monogram text (C28's initials rules); people show Slack's default avatar instead.
nonisolated package enum MonogramFace: Sendable, Hashable {
    /// One or two letters, uppercased in the user's locale.
    case initials(String)
    /// An emoji the name starts with, alone on the hue.
    case emoji(String)

    /// The text the face draws.
    package var text: String {
        switch self {
        case .initials(let text), .emoji(let text): text
        }
    }
}

/// C28's initials rules for rooms and spaces.
nonisolated package enum MonogramInitials {
    /// The face of a room's or space's monogram: the name's first letter at every size, an emoji alone; a name with
    /// no letter shows the room ID's first letter after its sigil.
    package static func room(name: String?, roomID: String, locale: Locale) -> MonogramFace {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, isEmoji(first) {
            return .emoji(String(first))
        }
        let letter = trimmed.first(where: \.isLetter) ?? trimmed.first(where: \.isNumber) ?? roomID.dropFirst().first(where: \.isLetter)
        return letter.map { .initials(String($0).uppercased(with: locale)) } ?? .initials("#")
    }

    /// Whether `character` is an emoji that should show alone.
    static func isEmoji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && character.unicodeScalars.count > 1)
            || (scalar.properties.isEmoji && scalar.value > 0x238C)
    }
}

/// Draws room and space monograms (C28): the hue's vertical gradient on a continuous rounded square at the table's
/// radius, and the face in `monogramText`, Semibold, 0.4 of the side for two initials and 0.5 for one, centred on the
/// cap height; an emoji at 0.55.
nonisolated package enum MonogramRenderer {
    /// The monogram of `face` on `hue` at `side`, as an image.
    @MainActor
    package static func image(_ face: MonogramFace, hue: MonogramPalette.Hue, side: CGFloat) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            MainActor.assumeIsolated {
                draw(face, hue: hue, in: rect, context: context)
            }
            return true
        }
    }

    /// Draws a monogram into `rect` of `context` (y up).
    @MainActor
    package static func draw(_ face: MonogramFace, hue: MonogramPalette.Hue, in rect: CGRect, context: CGContext) {
        let radius = FabricMetric.avatarRadius(side: rect.width)
        context.saveGState()
        context.addPath(Shapes.roundedRect(rect, radius: radius))
        context.clip()
        GradientDrawing.linear(
            [GradientStop(hue.top, at: 0), GradientStop(hue.bottom, at: 1)], from: CGPoint(x: rect.midX, y: rect.maxY),
            to: CGPoint(x: rect.midX, y: rect.minY), in: context)
        let ink = FabricColor.resolved(.monogramText, in: .light).color
        switch face {
        case .initials(let text):
            let count: MonogramInitialCount = text.count > 1 ? .two : .one
            drawCentredOnCapHeight(text, font: FabricFont.monogram(side: rect.width, initials: count), colour: ink, in: rect, context: context)
        case .emoji(let emoji):
            let font = FabricFont.emoji(size: rect.width * FabricFont.monogramEmojiShare)
            drawCentredOnCapHeight(emoji, font: font, colour: ink, in: rect, context: context)
        }
        context.restoreGState()
    }

    /// Draws `text` centred horizontally, with the cap height's middle on the tile's middle.
    private static func drawCentredOnCapHeight(_ text: String, font: NSFont, colour: NSColor, in rect: CGRect, context: CGContext) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: colour])
        let line = CTLineCreateWithAttributedString(string)
        let width = CTLineGetBoundsWithOptions(line, []).width
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.midX - width / 2, y: rect.midY - font.capHeight / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// An avatar (DESIGN.md C28): a continuous rounded square at C28's radius, never a circle, showing a photo, Slack's
/// default avatar for a person without one, or a room's or space's monogram, with presence or a corner badge cut out
/// of it so whatever lies behind shows through the gap. Decorative: not an accessibility element unless a control
/// carries it.
///
/// ```swift
/// let avatar = AvatarView(side: 36, surface: .card)
/// avatar.show(.defaultAvatar(userID: try UserId("@ava:example.org")))
/// avatar.mark = .presence(.online)
/// ```
package final class AvatarView: NSView {
    /// The side in points.
    package let side: CGFloat
    /// The surface it sits on.
    package var surface: AvatarSurface {
        didSet { update() }
    }
    /// What it shows.
    package private(set) var content: AvatarContent = .personNotKnown
    /// What overlaps its bottom trailing corner.
    package var mark: AvatarMark = .none {
        didSet { if mark != oldValue { updateMark() } }
    }
    /// Where the presence mark sits.
    package var presencePlacement = PresencePlacement.corner {
        didSet { if presencePlacement != oldValue { updateMark() } }
    }
    /// The locale initials are uppercased in.
    package var locale = Locale.current {
        didSet { update() }
    }
    /// The tile: photo or monogram, clipped to the rounded square, with the cut-out mask.
    private let tile = CALayer()
    /// The presence dot or ring.
    private let presence = CAShapeLayer()
    /// The corner badge.
    private let badge = CALayer()
    /// The display options' contrast: the presence mark and the seal take their increased-contrast values under
    /// Increase Contrast (2.6.5, 2.6.10, 2.9.9). A change redraws the mark (the rail's own avatar follows the window's
    /// options).
    package var contrast: ContrastSetting {
        didSet { if contrast != oldValue { updateMark() } }
    }

    /// An avatar of `side` on `surface`.
    package init(side: CGFloat, surface: AvatarSurface, contrast: ContrastSetting = .standard) {
        self.side = side
        self.surface = surface
        self.contrast = contrast
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        tile.frame = bounds
        tile.cornerCurve = .continuous
        tile.masksToBounds = true
        tile.contentsGravity = .resizeAspectFill
        layer?.addSublayer(tile)
        layer?.addSublayer(presence)
        badge.cornerCurve = .continuous
        badge.masksToBounds = true
        badge.contentsGravity = .resizeAspectFill
        layer?.addSublayer(badge)
        setAccessibilityElement(false)
        update()
    }

    /// Avatars are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The avatar's size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: side, height: side)
    }

    /// Shows `content`; a photo replaces the default avatar or monogram with a `quick` crossfade in production (the
    /// caller animates). A photo this avatar was waiting for (`show(_:photo:from:)`) is no longer shown when it arrives.
    package func show(_ content: AvatarContent) {
        releasePhoto()
        self.content = content
        update()
    }

    /// Shows `content` (a person's default avatar, a room's monogram) at once and `photo` in its place once `source`
    /// decodes it, also when it arrives after the view was drawn (C28: "while the image loads the default avatar shows"),
    /// as the sidebar's rows do. The wait ends when the avatar shows something else or leaves its window.
    package func show(_ content: AvatarContent, photo: MxcUri?, from source: (any RoomAvatarImages)?) {
        let kept = photo.flatMap { source?.keptPhoto($0) }
        show(kept.map(AvatarContent.photo) ?? content)
        guard let photo, let source else {
            return
        }
        let generation = photoGeneration
        let token = source.subscribe(photo, pixels: Int((side * 2).rounded())) { [weak self] image in
            guard let self, self.photoGeneration == generation else {
                return
            }
            self.content = .photo(image)
            self.update()
        }
        awaitedPhoto = (token, AvatarSourceReference(source: source))
    }

    /// Draws a person using the supplied photo address or a local membership read when only the user ID is known.
    package func show(person user: UserId, photo: MxcUri? = nil, in room: RoomId? = nil, from source: (any RoomAvatarImages)?) {
        let fallback = AvatarContent.defaultAvatar(userID: user)
        show(fallback, photo: photo, from: source)
        guard photo == nil, let source else {
            return
        }
        let lookup = ModelTasks()
        photoLookup = lookup
        lookup.spawn { [weak self, weak source] in
            guard let address = await source?.photoAddress(of: user, in: room), !Task.isCancelled else {
                return
            }
            self?.show(fallback, photo: address, from: source)
        }
    }

    /// The photo subscription this avatar waits on, if any.
    private var awaitedPhoto: (token: MediaInterestToken, reference: AvatarSourceReference)?
    /// The local member read for this avatar's current person.
    private var photoLookup: ModelTasks?
    /// The draw that owns the current subscription.
    private var photoGeneration: UInt64 = 0

    /// Stops waiting for a photo.
    private func releasePhoto() {
        photoGeneration &+= 1
        photoLookup?.cancelAll()
        photoLookup = nil
        if let awaited = awaitedPhoto {
            awaited.reference.source?.release(awaited.token)
        }
        awaitedPhoto = nil
    }

    /// Gives back subscriptions for photos used by views built offscreen as well as those added to a window.
    isolated deinit {
        releasePhoto()
    }

    /// An avatar that leaves its window stops waiting for its photo.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if FormKit.window(of: self) != nil, newWindow == nil {
            releasePhoto()
        }
    }

    /// Re-resolves colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    /// The radius from C28's table.
    package var cornerRadius: CGFloat {
        FabricMetric.avatarRadius(side: side)
    }

    /// The presence dot's frame (C29): its diameter from the table, its centre 0.3 of it inside the bottom trailing
    /// corner on each axis; on a sidebar row, where Slack's DM rows put it (`PresencePlacement.sidebarRow`); nil where
    /// the side carries no dot.
    package var presenceFrame: CGRect? {
        guard let diameter = FabricMetric.presenceDot(side: side) else {
            return nil
        }
        let inset: (x: CGFloat, y: CGFloat) =
            switch presencePlacement {
            case .corner: (0.3 * diameter, 0.3 * diameter)
            case .sidebarRow: PresencePlacement.sidebarRowInset
            }
        let centreX = userInterfaceLayoutDirection == .rightToLeft ? inset.x : side - inset.x
        return CGRect(x: centreX - diameter / 2, y: inset.y - diameter / 2, width: diameter, height: diameter)
    }

    /// The presence mark's colour as drawn, the dot's fill or the ring's stroke; nil while none shows (tests read it
    /// back).
    package var presenceColour: CGColor? {
        presence.isHidden ? nil : (presence.fillColor ?? presence.strokeColor)
    }

    /// The corner badge's frame (C28): 40 percent of the side, at least 10 pt, overhanging the corner by 2 pt.
    package var badgeFrame: CGRect {
        let badgeSide = FabricMetric.cornerBadge(side: side)
        let overhang: CGFloat = 2
        let x = userInterfaceLayoutDirection == .rightToLeft ? -overhang : side - badgeSide + overhang
        return CGRect(x: x, y: -overhang, width: badgeSide, height: badgeSide)
    }

    /// The hole's outline in the tile: the overlapping part grown by the cut-out width, or nil with no mark.
    package var cutOut: CGPath? {
        let cut = FabricMetric.cutOutWidth(side: side)
        switch mark {
        case .none:
            return nil
        case .presence:
            return presenceFrame.map { Shapes.ellipse($0.insetBy(dx: -cut, dy: -cut)) }
        case .badge:
            let frame = badgeFrame.insetBy(dx: -cut, dy: -cut)
            let radius = FabricMetric.avatarRadius(side: badgeFrame.width) + cut
            return Shapes.roundedRect(frame, radius: radius)
        }
    }

    /// Applies the content, the mark and the cut-out.
    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        tile.frame = bounds
        tile.cornerRadius = cornerRadius
        tile.contents = Self.image(of: content, side: side, locale: locale)
        tile.backgroundColor =
            content == .personNotKnown ? FabricColor.resolved(.skeleton, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor : nil
        applyMark()
    }

    /// Applies a new mark alone (C29: a presence change redraws the mark's layer and the tile's cut-out, never the
    /// tile's image, and lays nothing out), so a presence update for one person costs no row any layout.
    private func updateMark() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        applyMark()
    }

    /// Applies the mark and the cut-out to the layers; the tile's image stays.
    private func applyMark() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        if let hole = cutOut {
            let mask = CAShapeLayer()
            let path = CGMutablePath()
            path.addRect(bounds.insetBy(dx: -side, dy: -side))
            path.addPath(hole)
            mask.path = path
            mask.fillRule = .evenOdd
            tile.mask = mask
        } else {
            tile.mask = nil
        }
        presence.isHidden = true
        badge.isHidden = true
        switch mark {
        case .none:
            break
        case .presence(let state):
            guard let frame = presenceFrame else {
                break
            }
            presence.isHidden = false
            switch state {
            case .online:
                presence.path = Shapes.ellipse(frame)
                presence.fillColor = FabricColor.resolved(surface.presenceRole, in: appearance).color.cgColor
                presence.strokeColor = nil
                presence.lineWidth = 0
            case .away:
                let width = FabricMetric.presenceRingWidth(side: side)
                presence.path = Shapes.ellipse(frame.insetBy(dx: width / 2, dy: width / 2))
                presence.fillColor = nil
                presence.strokeColor = FabricColor.resolved(surface.awayRole, in: appearance).color.cgColor
                presence.lineWidth = width
            }
        case .badge(let content):
            badge.isHidden = false
            badge.frame = badgeFrame
            badge.cornerRadius = FabricMetric.avatarRadius(side: badgeFrame.width)
            switch content {
            case .seal: badge.contents = Self.sealImage(side: badgeFrame.width, appearance: appearance)
            case .avatar(let inner): badge.contents = Self.image(of: inner, side: badgeFrame.width, locale: locale)
            }
        }
    }

    /// The image of `content` at `side` for the tile's layer; nothing for a person not known yet, whose tile is filled.
    private static func image(of content: AvatarContent, side: CGFloat, locale: Locale) -> Any? {
        switch content {
        case .photo(let image): image
        case .personNotKnown: nil
        case .defaultAvatar, .roomMonogram: content.image(side: side, locale: locale)
        }
    }

    /// The server notices seal: `checkmark.seal.fill` with palette rendering, the seal in `accent` and the check white.
    private static func sealImage(side: CGFloat, appearance: DesignAppearance) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: SymbolName.checkmarkSealFill.rawValue, accessibilityDescription: nil) else {
            return nil
        }
        let accent = FabricColor.resolved(.accent, in: appearance).color
        let configuration = NSImage.SymbolConfiguration(pointSize: side, weight: .regular, scale: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, accent]))
        return symbol.withSymbolConfiguration(configuration)
    }
}

/// A direct conversation with two or more other members and no photo, everywhere but compact rows (C28 [D23]): two
/// avatars at 0.67 of the side, the second over the first at the bottom trailing corner, cut out of it. Never a third,
/// never a badge, never presence.
package final class MemberStackView: NSView {
    /// The first (top leading) member's avatar.
    package let first: AvatarView
    /// The second (bottom trailing) member's avatar.
    package let second: AvatarView

    /// A stack of `side` on `surface` showing two members.
    package init(side: CGFloat, surface: AvatarSurface, first firstMember: AvatarContent, second secondMember: AvatarContent) {
        let member = (side * Self.memberShare).rounded()
        first = AvatarView(side: member, surface: surface)
        second = AvatarView(side: member, surface: surface)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        first.show(firstMember)
        second.show(secondMember)
        first.frame.origin = CGPoint(x: 0, y: side - member)
        second.frame.origin = CGPoint(x: side - member, y: 0)
        addSubview(first)
        addSubview(second)
        setAccessibilityElement(false)
        applyCutOut()
    }

    /// Stacks are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Each member's share of the side.
    package static let memberShare: CGFloat = 0.67

    /// Cuts the second avatar's outline, grown by the cut-out width, out of the first.
    private func applyCutOut() {
        let cut = FabricMetric.cutOutWidth(side: frame.width)
        let hole = second.frame.offsetBy(dx: -first.frame.minX, dy: -first.frame.minY).insetBy(dx: -cut, dy: -cut)
        let radius = second.cornerRadius + cut
        let mask = CAShapeLayer()
        let path = CGMutablePath()
        path.addRect(first.bounds.insetBy(dx: -frame.width, dy: -frame.width))
        path.addPath(Shapes.roundedRect(hole, radius: radius))
        mask.path = path
        mask.fillRule = .evenOdd
        first.layer?.mask = mask
    }
}

/// Which members a member stack shows (C28, kept from revision 2's composite): the two most recent speakers other than
/// the user, then the earliest joined members, never the user and never a third.
nonisolated package enum MemberStackMembers {
    /// Up to two members, in the order the stack draws them (top leading first).
    package static func pick<Member: Hashable>(recentSpeakers: [Member], joinedMembers: [Member], ownUser: Member) -> [Member] {
        var picked: [Member] = []
        for member in recentSpeakers + joinedMembers where member != ownUser && !picked.contains(member) {
            picked.append(member)
            if picked.count == 2 {
                break
            }
        }
        return picked
    }
}

/// The count tile of compact rows (C28): a rounded square of the row's avatar size in `listTile` with its 1 pt edge,
/// holding the number of other joined members in 11 pt Semibold tabular `listText`, "9+" above nine.
package final class CountTileView: NSView {
    /// The number shown.
    package private(set) var count: Int
    /// The digits.
    package let label = NSTextField(labelWithString: "")
    /// The 1 pt `listTileEdge`, drawn inside the tile's outline.
    private let edge = InsideEdgeLayer()
    /// The list size, which sets the tile and its type.
    package let listSize: ListSize
    /// The display options' contrast: the fill, the edge (30 percent light, 50 dark) and the digits take their
    /// increased-contrast values under Increase Contrast (2.6.5, 2.9.9).
    package let contrast: ContrastSetting

    /// A tile at `listSize` showing `count` other members.
    package init(count: Int, listSize: ListSize = .medium, contrast: ContrastSetting = .standard) {
        self.count = count
        self.listSize = listSize
        self.contrast = contrast
        let side = FabricMetric.listRowAvatar(listSize)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric.avatarRadius(side: side)
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edge)
        label.font = FabricFont.font(.listCountTile, list: listSize)
        label.alignment = .center
        label.hideFromVoiceOver()
        addSubview(label)
        setAccessibilityElement(false)
        update(count: count)
    }

    /// Tiles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The tile's text: the count, "9+" above nine.
    package static func text(for count: Int) -> String {
        count > 9 ? "9+" : String(count)
    }

    /// Shows a new count.
    package func update(count: Int) {
        self.count = count
        label.stringValue = Self.text(for: count)
        needsLayout = true
    }

    /// Centres the digits.
    override package func layout() {
        super.layout()
        label.sizeToFit()
        label.frame.origin = CGPoint(x: (bounds.width - label.frame.width) / 2, y: (bounds.height - label.frame.height) / 2)
        applyColours()
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The fill, edge and digits in the current appearance and contrast.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        layer?.backgroundColor = FabricColor.resolved(.listTile, in: appearance).color.cgColor
        edge.place(
            in: bounds, radius: FabricMetric.avatarRadius(side: bounds.width), width: 1,
            colour: FabricColor.resolved(.listTileEdge, in: appearance).color.cgColor)
        label.textColor = FabricColor.resolved(.listText, in: appearance).color
    }
}

/// The header's facepile (C28, used by C35): up to three 20 pt avatars, each overlapping the one before by 5 pt, the
/// leading one on top, each overlap cut out of the avatar under it.
package final class FacepileView: NSView {
    /// The avatars, leading first.
    package let avatars: [AvatarView]

    /// A facepile of the first three of `members`.
    package init(members: [AvatarContent], surface: AvatarSurface = .card) {
        let side = FabricMetric[.facepileAvatar]
        avatars = members.prefix(Self.maximum).map { content in
            let view = AvatarView(side: side, surface: surface)
            view.show(content)
            return view
        }
        let width = side + CGFloat(max(0, avatars.count - 1)) * (side - Self.overlap)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: side))
        for (index, avatar) in avatars.enumerated().reversed() {
            avatar.frame.origin = CGPoint(x: CGFloat(index) * (side - Self.overlap), y: 0)
            addSubview(avatar)
        }
        setAccessibilityElement(false)
        applyCutOuts()
    }

    /// Facepiles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// At most three avatars.
    package static let maximum = 3
    /// Each overlaps the one before by 5 pt.
    package static let overlap: CGFloat = 5

    /// Cuts each avatar's leading neighbour, which lies over it, out of it.
    private func applyCutOuts() {
        for (index, avatar) in avatars.enumerated() where index > 0 {
            let above = avatars[index - 1]
            let cut = FabricMetric.cutOutWidth(side: avatar.side)
            let hole = above.frame.offsetBy(dx: -avatar.frame.minX, dy: -avatar.frame.minY).insetBy(dx: -cut, dy: -cut)
            let radius = above.cornerRadius + cut
            let mask = CAShapeLayer()
            let path = CGMutablePath()
            path.addRect(avatar.bounds.insetBy(dx: -avatar.side, dy: -avatar.side))
            path.addPath(Shapes.roundedRect(hole, radius: radius))
            mask.path = path
            mask.fillRule = .evenOdd
            avatar.layer?.mask = mask
        }
    }
}

extension AvatarContent {
    /// The one place a generated picture is chosen and drawn (C28): a person's default avatar from their user ID alone, a
    /// room's monogram from its room ID and name, a person not known yet as the neutral `skeleton` tile; a photo as it
    /// is. Every view and menu that draws a person or a room without a photo goes through here
    /// (`GeneratedPictureInventoryTests` fails on any other caller of the palettes or renderers).
    @MainActor
    package func image(side: CGFloat, locale: Locale = .current) -> NSImage {
        switch self {
        case .photo(let image):
            return NSImage(cgImage: image, size: CGSize(width: side, height: side))
        case .defaultAvatar(let userID):
            return DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: userID), side: side)
        case .roomMonogram(let roomID, let name):
            return MonogramRenderer.image(MonogramInitials.room(name: name, roomID: roomID, locale: locale), hue: MonogramPalette.hue(for: roomID), side: side)
        case .personNotKnown:
            return NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
                FabricColor.color(.skeleton).setFill()
                NSBezierPath(roundedRect: rect, xRadius: FabricMetric.avatarRadius(side: side), yRadius: FabricMetric.avatarRadius(side: side)).fill()
                return true
            }
        }
    }
}
