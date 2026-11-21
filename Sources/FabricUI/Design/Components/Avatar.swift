package import AppKit
package import FabricCore
package import FabricComponents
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
package final class AvatarView: AvatarFace {
    /// The surrounding sidebar palette, for the neutral tile and presence mark.
    package var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { update() } }
    }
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
        didSet { if case .roomMonogram = content { updateTile() } }
    }
    /// The display options' contrast: the presence mark and the seal take their increased-contrast values under
    /// Increase Contrast (2.6.5, 2.6.10, 2.9.9). A change redraws the mark (the rail's own avatar follows the window's
    /// options).
    package var contrast: ContrastSetting {
        didSet { if contrast != oldValue { update() } }
    }

    /// An avatar of `side` on `surface`.
    package init(side: CGFloat, surface: AvatarSurface, contrast: ContrastSetting = .standard) {
        self.surface = surface
        self.contrast = contrast
        super.init(side: side, metrics: Metrics(
            presenceDiameter: FabricMetric.presenceDot(side: side), ringWidth: FabricMetric.presenceRingWidth(side: side),
            badgeSide: FabricMetric.cornerBadge(side: side), cutOut: FabricMetric.cutOutWidth(side: side)))
        picture.onPictureChange = { [weak self] state in
            guard let self else { return }
            if let image = state.pixels {
                content = .photo(image)
            } else if let user = state.user {
                content = .defaultAvatar(userID: user)
            }
        }
        update()
    }

    /// Avatars are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows a prepared tile for a room, person, or placeholder.
    package func show(_ content: AvatarContent) {
        self.content = content
        updateTile()
        update()
    }

    /// Shows a room or person's known address, preserving the appropriate fallback during loading.
    package func show(_ content: AvatarContent, photo: MxcUri?, from source: (any RoomAvatarImages)?) {
        if case .defaultAvatar(let user) = content {
            bindPerson(user, photo: photo, in: nil, from: source, lookupIfMissing: false)
            return
        }
        if let photo, let source {
            self.content = content
            let fallback = content == .personNotKnown ? nil : content.image(side: side, locale: locale)
            picture.showRoom(fallback, photo: photo, from: source)
            update()
        } else {
            show(content)
        }
    }

    /// Draws a person from the account source, looking up the address if the caller has only the user ID.
    package func show(person user: UserId, photo: MxcUri? = nil, in room: RoomId? = nil, from source: (any RoomAvatarImages)?) {
        bindPerson(user, photo: photo, in: room, from: source, lookupIfMissing: true)
    }

    /// Binds the picture and keeps the existing composed avatar's metadata current for callers that inspect it.
    private func bindPerson(
        _ user: UserId, photo: MxcUri?, in room: RoomId?, from source: (any RoomAvatarImages)?, lookupIfMissing: Bool
    ) {
        picture.show(person: PersonPictureInput(user: user, photo: photo, room: room, lookupIfMissing: lookupIfMissing), from: source)
    }

    /// Stops waiting for the picture when its row no longer wants it.
    package func releasePhoto() {
        picture.releasePicture()
    }

    /// Re-resolves colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    /// The current picture object, for tests of updates to this avatar's surrounding marks.
    package var pictureIdentity: AnyObject? {
        picture.artworkIdentity
    }

    /// The presence frame in the slot's selected placement, whether or not it currently shows.
    package var presenceFrame: CGRect? {
        presenceInset.flatMap { frameForPresence(inset: $0) }
    }

    /// How far the mark sits inside the trailing edge and above the bottom.
    private var presenceInset: CGPoint? {
        guard let diameter = presenceDiameter else { return nil }
        switch presencePlacement {
        case .corner: return CGPoint(x: 0.3 * diameter, y: 0.3 * diameter)
        case .sidebarRow: return CGPoint(x: PresencePlacement.sidebarRowInset.x, y: PresencePlacement.sidebarRowInset.y)
        }
    }

    /// Updates a prepared picture or room monogram through the same picture.
    private func updateTile() {
        switch content {
        case .photo(let image):
            picture.show(.photo(nil, image))
        case .personNotKnown:
            picture.show(.unknown)
        case .defaultAvatar(let user):
            picture.show(.generated(user))
        case .roomMonogram:
            picture.showRoom(content.image(side: side, locale: locale))
        }
    }

    /// Resolves the neutral tile and the current mark on the active surface.
    private func update() {
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: contrast)
        let unknownFill = sidebarPalette == .workspace ? FabricColor.resolved(.skeleton, in: appearance).color
            : sidebarPalette.color(.listSkeleton, in: appearance)
        applyAppearance(unknownFill: unknownFill, mark: resolvedMark(in: appearance))
    }

    /// Resolves only the corner mark when presence or its placement changes.
    private func updateMark() {
        showMark(resolvedMark(in: sidebarPalette.appearance(effectiveAppearance, contrast: contrast)))
    }

    /// Maps the account or room's visible state to the component's mark.
    private func resolvedMark(in appearance: DesignAppearance) -> Mark {
        switch mark {
        case .none:
            return .none
        case .presence(let state):
            guard let inset = presenceInset else { return .none }
            let role = state == .online ? surface.presenceRole : surface.awayRole
            return .presence(ink: sidebarPalette.color(role, in: appearance), ring: state == .away, inset: inset)
        case .badge(.seal):
            return .badge(Self.sealImage(side: badgeFrame.width, appearance: appearance))
        case .badge(.avatar(let inner)):
            return .badge(Self.image(of: inner, side: badgeFrame.width, locale: locale))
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
package final class MemberStackView: PortraitPileView {
    /// The first (top leading) member's avatar.
    package let first: AvatarView
    /// The second (bottom trailing) member's avatar.
    package let second: AvatarView

    /// A stack of `side` on `surface` showing two members.
    package init(side: CGFloat, surface: AvatarSurface, first firstMember: AvatarContent, second secondMember: AvatarContent) {
        let member = (side * Self.memberShare).rounded()
        first = AvatarView(side: member, surface: surface)
        second = AvatarView(side: member, surface: surface)
        super.init(first: first, second: second, side: side, cutOut: FabricMetric.cutOutWidth(side: side))
        first.show(firstMember)
        second.show(secondMember)
    }

    /// Stacks are never decoded from archives.
    package required init?(coder: NSCoder) { nil }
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
package final class CountTileView: AvatarCountTile {
    /// The list size of this tile.
    package let listSize: ListSize
    /// The display options' contrast.
    package let contrast: ContrastSetting

    /// A tile at `listSize` in the sidebar's palette showing `count` other members.
    package init(count: Int, listSize: ListSize = .medium, contrast: ContrastSetting = .standard) {
        self.listSize = listSize
        self.contrast = contrast
        super.init(
            count: count, side: FabricMetric.listRowAvatar(listSize),
            font: FabricFont.font(.listCountTile, list: listSize)
        ) { appearance in
            let design = DesignAppearance(appearance, contrast: contrast)
            return Palette(
                fill: FabricColor.resolved(.listTile, in: design).color,
                edge: FabricColor.resolved(.listTileEdge, in: design).color,
                ink: FabricColor.resolved(.listText, in: design).color)
        }
    }

    /// Tiles are never decoded from archives.
    package required init?(coder: NSCoder) { nil }
}

/// The header's overlapping people, resolved to their individual avatar content.
package final class FacepileView: PortraitPileView {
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
        super.init(faces: avatars, side: side, cutOutWidth: FabricMetric.cutOutWidth(side:))
    }

    /// Facepiles are never decoded from archives.
    package required init?(coder: NSCoder) { nil }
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
            return PersonPictureState.photo(nil, image).menuImage(size: .avatar(side), clipPhoto: false)
        case .defaultAvatar(let userID):
            return PersonPictureState.generated(userID).menuImage(size: .avatar(side))
        case .roomMonogram(let roomID, let name):
            return MonogramRenderer.image(MonogramInitials.room(name: name, roomID: roomID, locale: locale), hue: MonogramPalette.hue(for: roomID), side: side)
        case .personNotKnown:
            return PersonPictureState.unknown.menuImage(size: .avatar(side), unknownFill: FabricColor.color(.skeleton))
        }
    }
}
