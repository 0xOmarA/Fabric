package import AppKit
package import FabricProtocol
package import Foundation

/// What an avatar shows (DESIGN.md C28).
nonisolated package enum AvatarContent: Sendable, Hashable {
    /// A person's or room's photo, already decoded and centre-cropped.
    case photo(CGImage)
    /// A person without a photo: the hue from the user ID, the initials from the display name.
    case personMonogram(userID: String, name: String?)
    /// A room or space without a photo: the hue from the room ID, the name's first letter.
    case roomMonogram(roomID: String, name: String?)

    /// Two photos are the same when they are the same image object.
    package static func == (lhs: AvatarContent, rhs: AvatarContent) -> Bool {
        switch (lhs, rhs) {
        case (.photo(let a), .photo(let b)): a === b
        case (.personMonogram(let a, let b), .personMonogram(let c, let d)): a == c && b == d
        case (.roomMonogram(let a, let b), .roomMonogram(let c, let d)): a == c && b == d
        default: false
        }
    }

    /// Hashes the case and its identifying values.
    package func hash(into hasher: inout Hasher) {
        switch self {
        case .photo(let image): hasher.combine(ObjectIdentifier(image))
        case .personMonogram(let id, let name): hasher.combine(0); hasher.combine(id); hasher.combine(name)
        case .roomMonogram(let id, let name): hasher.combine(1); hasher.combine(id); hasher.combine(name)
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
}

/// The monogram's text or figure (C28's initials rules).
nonisolated package enum MonogramFace: Sendable, Hashable {
    /// One or two letters, uppercased in the user's locale.
    case initials(String)
    /// An emoji the name starts with, alone on the hue.
    case emoji(String)
    /// A person whose name yields no character: `person.fill`.
    case personFigure
}

/// C28's initials rules.
nonisolated package enum MonogramInitials {
    /// The face of a person's monogram at `side`: `PersonNameComponentsFormatter`'s abbreviation, else the first letter
    /// of each of the first two words (punctuation and "@" skipped), a bare user ID giving its localpart's first
    /// letter; below 28 pt only the first initial.
    package static func person(name: String?, userID: String, side: CGFloat, locale: Locale) -> MonogramFace {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed.isEmpty ? userID : trimmed
        guard let first = source.first else {
            return .personFigure
        }
        if isEmoji(first) {
            return .emoji(String(first))
        }
        var letters: String
        if isUserID(source) {
            letters = source.dropFirst().first { $0.isLetter || $0.isNumber }.map(String.init) ?? ""
        } else if let formatted = formatted(source, locale: locale) {
            letters = formatted
        } else {
            letters = String(source.split(whereSeparator: \.isWhitespace).prefix(2).compactMap { word in word.first { $0.isLetter || $0.isNumber } })
        }
        guard !letters.isEmpty else {
            return .personFigure
        }
        if side < FabricFont.monogramTwoInitialsFrom {
            letters = String(letters.prefix(1))
        }
        return .initials(letters.uppercased(with: locale))
    }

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

    /// The formatter's abbreviation when it gives one or two letters.
    private static func formatted(_ name: String, locale: Locale) -> String? {
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .abbreviated
        formatter.locale = locale
        guard let components = formatter.personNameComponents(from: name) else {
            return nil
        }
        let abbreviation = formatter.string(from: components).filter { !$0.isWhitespace }
        guard !abbreviation.isEmpty, abbreviation.count <= 2, abbreviation.allSatisfy(\.isLetter) else {
            return nil
        }
        return abbreviation
    }

    /// Whether `name` is a bare Matrix user ID.
    private static func isUserID(_ name: String) -> Bool {
        name.hasPrefix("@") && name.contains(":") && !name.contains(where: \.isWhitespace)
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

/// Draws monograms (C28): the hue's vertical gradient on a continuous rounded square at the table's radius, and the
/// face in `monogramText`, Semibold, 0.4 of the side for two initials and 0.5 for one, centred on the cap height; an
/// emoji at 0.55; the fallback figure at 70 percent with its lowest point on the tile's bottom edge.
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
            let font = NSFont.systemFont(ofSize: rect.width * FabricFont.monogramEmojiShare)
            drawCentredOnCapHeight(emoji, font: font, colour: ink, in: rect, context: context)
        case .personFigure:
            drawFigure(in: rect, colour: ink)
        }
        context.restoreGState()
    }

    /// The figure's share of the side (C28: 70 percent).
    package static let figureShare: CGFloat = 0.7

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

    /// Draws `person.fill` at 70 percent, its ink's lowest point on the bottom edge, clipped by the tile.
    @MainActor
    private static func drawFigure(in rect: CGRect, colour: NSColor) {
        let size = rect.width * figureShare
        guard let symbol = FabricSymbol.image(SymbolUse(.personFill, size)) else {
            return
        }
        let ink = SymbolInk.bounds(of: symbol) ?? CGRect(origin: .zero, size: symbol.size)
        let tinted = NSImage(size: symbol.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            colour.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        let origin = CGPoint(x: rect.midX - ink.midX, y: rect.minY - ink.minY)
        tinted.draw(in: CGRect(origin: origin, size: symbol.size))
    }
}

/// An avatar (DESIGN.md C28): a continuous rounded square at C28's radius, never a circle, showing a photo or a
/// monogram, with presence or a corner badge cut out of it so whatever lies behind shows through the gap. Decorative:
/// not an accessibility element unless a control carries it.
///
/// ```swift
/// let avatar = AvatarView(side: 36, surface: .card)
/// avatar.show(.personMonogram(userID: "@ava:example.org", name: "Ava Chen"))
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
    package private(set) var content: AvatarContent = .personMonogram(userID: "", name: nil)
    /// What overlaps its bottom trailing corner.
    package var mark: AvatarMark = .none {
        didSet { if mark != oldValue { updateMark() } }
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
    /// Increase Contrast (2.6.5, 2.6.10, 2.9.9).
    package let contrast: ContrastSetting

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

    /// Shows `content`; a photo replaces the monogram with a `quick` crossfade in production (the caller animates).
    package func show(_ content: AvatarContent) {
        self.content = content
        update()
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
    /// corner on each axis; nil where the side carries no dot.
    package var presenceFrame: CGRect? {
        guard let diameter = FabricMetric.presenceDot(side: side) else {
            return nil
        }
        let inset = 0.3 * diameter
        let centreX = userInterfaceLayoutDirection == .rightToLeft ? inset : side - inset
        return CGRect(x: centreX - diameter / 2, y: inset - diameter / 2, width: diameter, height: diameter)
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
            let colour = FabricColor.resolved(surface.presenceRole, in: appearance).color.cgColor
            switch state {
            case .online:
                presence.path = Shapes.ellipse(frame)
                presence.fillColor = colour
                presence.strokeColor = nil
                presence.lineWidth = 0
            case .away:
                let width = FabricMetric.presenceRingWidth(side: side)
                presence.path = Shapes.ellipse(frame.insetBy(dx: width / 2, dy: width / 2))
                presence.fillColor = nil
                presence.strokeColor = colour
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

    /// The image of `content` at `side`.
    private static func image(of content: AvatarContent, side: CGFloat, locale: Locale) -> Any? {
        switch content {
        case .photo(let image):
            return image
        case .personMonogram(let userID, let name):
            return MonogramRenderer.image(
                MonogramInitials.person(name: name, userID: userID, side: side, locale: locale), hue: MonogramPalette.hue(for: userID), side: side)
        case .roomMonogram(let roomID, let name):
            return MonogramRenderer.image(MonogramInitials.room(name: name, roomID: roomID, locale: locale), hue: MonogramPalette.hue(for: roomID), side: side)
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
        label.setAccessibilityElement(false)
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
