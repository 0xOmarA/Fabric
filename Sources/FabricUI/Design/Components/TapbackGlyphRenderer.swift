package import AppKit

/// The six classic tapbacks (D21), in the palette's order.
nonisolated package enum ClassicTapback: String, CaseIterable, Sendable {
    /// Heart.
    case heart
    /// Thumbs up.
    case thumbsUp
    /// Thumbs down.
    case thumbsDown
    /// "HA HA".
    case laugh
    /// "‼".
    case exclamation
    /// "?".
    case question

    /// The symbol, or nothing for "HA HA", which is drawn as text.
    package var symbol: SymbolRole? {
        switch self {
        case .heart: .tapbackHeart
        case .thumbsUp: .tapbackThumbsUp
        case .thumbsDown: .tapbackThumbsDown
        case .laugh: nil
        case .exclamation: .tapbackExclamation
        case .question: .tapbackQuestion
        }
    }

    /// The glyph's colour on another's badge (DESIGN.md 2.6 `tapbackHeart`, `tapbackGlyphs`).
    package var colour: ColourValue {
        switch self {
        case .heart: .role(.tapbackHeart)
        case .thumbsUp: .appKit(.systemYellow)
        case .thumbsDown: .appKit(.systemOrange)
        case .laugh: .appKit(.systemBlue)
        case .exclamation: .appKit(.systemRed)
        case .question: .appKit(.systemPurple)
        }
    }
}

/// Whose badge a glyph sits on.
nonisolated package enum TapbackOwnership: Sendable, Hashable, CaseIterable {
    /// Another's reaction on a grey badge: the glyph in its own colour with Fabric's gradient.
    case other
    /// One's own reaction on a blue badge: every glyph white and flat.
    case own
}

/// Draws the classic tapback glyphs (DESIGN.md 2.8): each symbol at 15 pt bold, filled with Fabric's vertical gradient,
/// from the glyph colour blended `glyphLift` (0.146 [M 71]) toward white at the top to the glyph colour at the bottom,
/// drawn over the symbol's coverage with the source-in blend mode. P7 found that the system's gradient rendering mode
/// draws the same pixels as flat, so the look needs Fabric's own gradient. "HA HA" is two lines of 7 pt SF Pro Rounded
/// heavy whose outlines clip the same gradient. On one's own badge every glyph is white and flat.
///
/// ```swift
/// let glyph = TapbackGlyphRenderer.image(.thumbsUp, ownership: .other, appearance: .dark)
/// ```
nonisolated package enum TapbackGlyphRenderer {
    /// How far the top of a glyph blends toward white [M 71].
    package static let glyphLift: CGFloat = 0.146
    /// The symbols' point size.
    package static let pointSize: CGFloat = 15
    /// The glyph box every tapback is drawn in, in points.
    package static let glyphSide: CGFloat = 20

    /// The glyph's top and bottom colours.
    package static func gradient(_ tapback: ClassicTapback, ownership: TapbackOwnership, appearance: DesignAppearance) -> BubbleStops {
        let white = FabricColor.resolved(.white, in: appearance)
        switch ownership {
        case .own:
            return BubbleStops(top: white, bottom: white)
        case .other:
            let base = FabricColor.resolved(tapback.colour, in: appearance)
            return BubbleStops(top: base.mixed(toward: white, by: glyphLift), bottom: base)
        }
    }

    /// The glyph as an image of `glyphSide` points, transparent outside its ink.
    package static func image(_ tapback: ClassicTapback, ownership: TapbackOwnership, appearance: DesignAppearance) -> NSImage {
        NSImage(size: CGSize(width: glyphSide, height: glyphSide), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            draw(tapback, ownership: ownership, appearance: appearance, in: rect, context: context)
            return true
        }
    }

    /// Draws the glyph centred in `rect` of `context` (not flipped).
    package static func draw(
        _ tapback: ClassicTapback, ownership: TapbackOwnership, appearance: DesignAppearance, in rect: CGRect, context: CGContext
    ) {
        let stops = gradient(tapback, ownership: ownership, appearance: appearance)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let symbol = tapback.symbol {
            drawSymbol(symbol, in: rect)
        } else {
            drawLaugh(in: rect, context: context)
        }
        context.setBlendMode(.sourceIn)
        let ink = inkBounds(of: tapback, in: rect)
        NSGradient(starting: stops.top.color, ending: stops.bottom.color)?.draw(
            from: CGPoint(x: ink.midX, y: ink.maxY), to: CGPoint(x: ink.midX, y: ink.minY), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Where the glyph's ink lies in `rect`.
    package static func inkBounds(of tapback: ClassicTapback, in rect: CGRect) -> CGRect {
        guard let role = tapback.symbol, let symbol = FabricSymbol.image(role, pointSize: pointSize, weight: .bold) else {
            let height = laughLineHeight * 2
            return CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        }
        let size = symbol.size
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The distance between the two "HA" lines.
    private static let laughLineHeight: CGFloat = 7.5

    /// The symbol, opaque, centred.
    private static func drawSymbol(_ role: SymbolRole, in rect: CGRect) {
        guard let symbol = FabricSymbol.image(role, pointSize: pointSize, weight: .bold) else {
            return
        }
        symbol.draw(in: inkBounds(of: ClassicTapback.allCases.first { $0.symbol == role } ?? .heart, in: rect))
    }

    /// "HA HA" in two lines of 7 pt SF Pro Rounded heavy, centred.
    private static func drawLaugh(in rect: CGRect, context: CGContext) {
        let font = FabricFont.tapbackLaugh
        let attributed = NSAttributedString(string: "HA", attributes: [.font: font, .foregroundColor: FabricColor.color(.white)])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        for index in 0..<2 {
            let baseline = rect.midY + (index == 0 ? 0.5 : -laughLineHeight + 0.5)
            context.textPosition = CGPoint(x: rect.midX - bounds.width / 2 - bounds.minX, y: baseline)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}
