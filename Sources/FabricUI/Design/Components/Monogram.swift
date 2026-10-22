package import AppKit
package import Foundation

/// What a monogram shows (DESIGN.md C1).
nonisolated package enum MonogramContent: Sendable, Hashable {
    /// One or two initials, uppercased in the user's locale.
    case initials(String)
    /// The emoji a name starts with, alone.
    case emoji(String)
    /// A person without a name or initials: `person.fill`.
    case person
    /// A room without a name: `person.2.fill`.
    case room
}

/// Whose monogram it is: a person or a room decides the placeholder symbol and the fill.
nonisolated package enum MonogramSubject: Sendable, Hashable {
    /// A person: the monogram gradient.
    case person
    /// A room with no photo and no composite (D23): a flat circle in one of the palette's hues.
    case room(paletteIndex: Int)
}

/// The initials rule of DESIGN.md C1.
///
/// `PersonNameComponentsFormatter` with `style = .abbreviated` on the display name; when it gives nothing usable (a bare
/// user ID, a name that is not a person's name), the first letter of each of the first two words, skipping
/// punctuation and "@", uppercased with the user's locale. A name that starts with an emoji shows that emoji alone.
///
/// ```swift
/// MonogramInitials.content(of: "Alice Chen", subject: .person, locale: locale)    // .initials("AC")
/// MonogramInitials.content(of: "@bob:example.org", subject: .person, locale: locale)   // .initials("B")
/// ```
nonisolated package enum MonogramInitials {
    /// The monogram content of `name`.
    package static func content(of name: String?, subject: MonogramSubject, locale: Locale) -> MonogramContent {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else {
            return placeholder(for: subject)
        }
        if isEmoji(first) {
            return .emoji(String(first))
        }
        if !isUserID(trimmed), let formatted = formatted(trimmed, locale: locale) {
            return .initials(formatted.uppercased(with: locale))
        }
        let letters = trimmed.split(whereSeparator: \.isWhitespace).prefix(2).compactMap { word in
            word.first { $0.isLetter || $0.isNumber }
        }
        guard !letters.isEmpty else {
            return placeholder(for: subject)
        }
        return .initials(String(letters).uppercased(with: locale))
    }

    /// The room monogram's palette index: FNV-1a 64 of the room ID's UTF-8 bytes modulo the palette's size (D23), so a
    /// room keeps its colour across runs and machines.
    package static func paletteIndex(roomID: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in roomID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(FabricColor.roomMonogramPalette.count))
    }

    /// The placeholder of a subject without a name.
    private static func placeholder(for subject: MonogramSubject) -> MonogramContent {
        switch subject {
        case .person: .person
        case .room: .room
        }
    }

    /// The formatter's abbreviation of `name` when it is made of letters only, else nothing.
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

    /// Whether `name` is a bare Matrix user ID ("@localpart:server").
    private static func isUserID(_ name: String) -> Bool {
        name.hasPrefix("@") && name.contains(":") && !name.contains(where: \.isWhitespace)
    }

    /// Whether a character is an emoji that shows as one (not a digit or "#" with an emoji form).
    private static func isEmoji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && character.unicodeScalars.count > 1)
            || (scalar.properties.isEmoji && scalar.value > 0x238C)
    }
}

/// Draws monograms (DESIGN.md C1): a person's vertical gradient from `monogramTop` to `monogramBottom` (the measured
/// violet-grey in dark, the system grey in light, D35) or a room's flat palette hue, with white initials in the
/// `monogram` type, an emoji, or the placeholder symbol in white at 55 percent of the diameter, bottom-aligned.
///
/// ```swift
/// let image = MonogramRenderer.image(.initials("AC"), subject: .person, diameter: 40, appearance: .dark)
/// ```
nonisolated package enum MonogramRenderer {
    /// The placeholder symbol's size as a share of the diameter.
    package static let placeholderShare: CGFloat = 0.55

    /// The monogram as an image of `diameter` points (its representations draw at any backing scale).
    package static func image(_ content: MonogramContent, subject: MonogramSubject, diameter: CGFloat, appearance: DesignAppearance) -> NSImage {
        NSImage(size: CGSize(width: diameter, height: diameter), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            draw(content, subject: subject, in: rect, context: context, appearance: appearance)
            return true
        }
    }

    /// Draws the monogram into `rect` of `context` (not flipped).
    package static func draw(
        _ content: MonogramContent, subject: MonogramSubject, in rect: CGRect, context: CGContext, appearance: DesignAppearance
    ) {
        context.saveGState()
        context.addEllipse(in: rect)
        context.clip()
        let stops = fillStops(subject: subject, appearance: appearance)
        NSGradient(starting: stops.top.color, ending: stops.bottom.color)?.draw(in: rect, angle: -90)
        context.restoreGState()
        switch content {
        case .initials(let text), .emoji(let text):
            drawText(text, in: rect, context: context)
        case .person:
            drawPlaceholder(.personPlaceholder, in: rect)
        case .room:
            drawPlaceholder(.roomPlaceholder, in: rect)
        }
    }

    /// The fill's top and bottom colours.
    package static func fillStops(subject: MonogramSubject, appearance: DesignAppearance) -> BubbleStops {
        switch subject {
        case .person:
            return BubbleStops(
                top: FabricColor.resolved(.monogramTop, in: appearance), bottom: FabricColor.resolved(.monogramBottom, in: appearance))
        case .room(let index):
            let palette = FabricColor.roomMonogramPalette
            let hue = palette[((index % palette.count) &+ palette.count) % palette.count]
            let flat = FabricColor.resolved(.appKit(hue), in: appearance)
            return BubbleStops(top: flat, bottom: flat)
        }
    }

    /// White initials or an emoji centred in `rect`.
    private static func drawText(_ text: String, in rect: CGRect, context: CGContext) {
        let font = FabricFont.monogram(diameter: rect.width)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: FabricColor.color(.white)])
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.midX - bounds.width / 2 - bounds.minX, y: rect.midY - bounds.height / 2 - bounds.minY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The placeholder symbol in white at 55 percent of the diameter, bottom-aligned as Messages' generic contact.
    private static func drawPlaceholder(_ role: SymbolRole, in rect: CGRect) {
        let side = rect.width * placeholderShare
        guard let symbol = FabricSymbol.image(role, pointSize: side, weight: .regular) else {
            return
        }
        let tinted = NSImage(size: symbol.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            FabricColor.color(.white).set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        let scaleDown = min(side / max(tinted.size.width, 1), side / max(tinted.size.height, 1))
        let size = CGSize(width: tinted.size.width * scaleDown, height: tinted.size.height * scaleDown)
        tinted.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.minY, width: size.width, height: size.height))
    }
}
