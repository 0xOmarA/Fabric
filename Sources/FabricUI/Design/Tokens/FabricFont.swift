package import AppKit
package import FabricTextLayout

nonisolated package struct TextStyle: Sendable, Hashable {
    package let pointSize: CGFloat
    package let weight: LatoWeight
    package let design: FontDesign
    package let slant: LatoSlant
    package let scaling: TextScaling
    package let lineHeight: CGFloat?

    init(
        _ pointSize: CGFloat, _ weight: LatoWeight, design: FontDesign = .standard,
        slant: LatoSlant = .upright, scaling: TextScaling = .fixed, lineHeight: CGFloat? = nil
    ) {
        self.pointSize = pointSize
        self.weight = weight
        self.design = design
        self.slant = slant
        self.scaling = scaling
        self.lineHeight = lineHeight
    }

    package func pointSize(at scale: TranscriptScale = .standard, list: ListSize = .medium) -> CGFloat {
        scaling.size(pointSize, scale: scale, list: list)
    }

    package func lineHeight(at scale: TranscriptScale = .standard) -> CGFloat? {
        guard let lineHeight, scaling == .transcript else { return lineHeight }
        return TextScaling.roundedToHalf(lineHeight * scale.factor)
    }
}

nonisolated package enum TextScaling: Sendable, Hashable {
    /// The same at every text and sidebar size.
    case fixed
    /// The transcript's text size.
    case transcript
    /// The sidebar size: the small and large values (the medium one is the role's size).
    case list(small: CGFloat, large: CGFloat)

    /// `medium` at `scale` and `list`.
    package func size(_ medium: CGFloat, scale: TranscriptScale, list: ListSize) -> CGFloat {
        switch self {
        case .fixed: medium
        case .transcript: Self.roundedToHalf(medium * scale.factor)
        case .list(let small, let large):
            list.value(small: small, medium: medium, large: large)
        }
    }

    /// `value` rounded to the nearest 0.5 pt, as 2.2 rounds scaled sizes and line heights.
    package static func roundedToHalf(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    /// `value` rounded up to the next 0.5 pt: the room that holds text laid out on 22.5 pt lines, whole lines and no more.
    package static func roundedUpToHalf(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded(.up) / 2
    }
}

extension LatoWeight {
    nonisolated var appKit: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
    }
}

nonisolated package enum FontDesign: Sendable, Hashable {
    case standard
    case monospaced
    case monospacedDigits
}

/// The fonts of the text roles (DESIGN.md 2.2), as `NSFont`s in Lato and Roboto Mono only (`Typeface`, `fontsAreLatoOrMonaco`).
///
/// ```swift
/// label.font = FabricFont.font(.listRow, list: listSize)
/// text.font = FabricFont.font(.messageBody, scale: settings.transcriptScale)
/// ```
nonisolated package enum FabricFont {
    /// The compact native About window uses Fabric's same text family as the rest of the app.
    @MainActor enum AboutWindow {
        /// The application name under the icon.
        static let name = FabricFont.font(size: 13, weight: .bold, design: .standard)
        /// The version, build and optional copyright.
        static let detail = FabricFont.font(size: 11, weight: .regular, design: .standard)
    }

    /// The measured text styles in the toolbar search results popover.
    @MainActor enum SearchPopover {
        /// The regular suggestion title.
        static let title = FabricFont.font(size: 15, weight: .regular, design: .standard)
        /// The title of a person or an emphasized query.
        static let highlight = FabricFont.font(size: 15, weight: .black, design: .standard)
        /// The message sender's title.
        static let sender = FabricFont.font(size: 13, weight: .regular, design: .standard)
        /// The result context and filter syntax.
        static let subtitle = FabricFont.font(size: 13, weight: .regular, design: .standard)
        /// The message preview's timestamp and the keyboard hint label.
        static let time = FabricFont.font(size: 13, weight: .regular, design: .standard)
        /// The message excerpt.
        static let body = FabricFont.font(size: 15, weight: .regular, design: .standard)
        /// The section label and its action.
        static let header = FabricFont.font(size: 13, weight: .regular, design: .standard)
        /// The quick-filter label.
        static let chip = FabricFont.font(size: 12.5, weight: .regular, design: .standard)
        /// The symbol in a keyboard hint.
        static let key = FabricFont.font(size: 11, weight: .semibold, design: .standard)
    }

    /// The conversation header's privacy badge.
    @MainActor static let headerPrivacyBadge = font(size: 11.5, weight: .semibold, design: .standard)

    /// The font of `role` at `scale` and `list`.
    package static func font(_ role: TextRole, scale: TranscriptScale = .standard, list: ListSize = .medium) -> NSFont {
        let style = role.style
        return font(size: style.pointSize(at: scale, list: list), weight: style.weight, design: style.design, slant: style.slant)
    }

    /// The text attributes of `role`: its font and exact line height for attributed strings.
    package static func attributes(_ role: TextRole, scale: TranscriptScale = .standard, list: ListSize = .medium) -> [NSAttributedString.Key: Any] {
        let style = role.style
        var attributes: [NSAttributedString.Key: Any] = [.font: font(role, scale: scale, list: list)]
        if let height = style.lineHeight(at: scale) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            attributes[.paragraphStyle] = paragraph
        }
        return attributes
    }

    /// The monogram's font for a tile of `side` points (2.2 `monogram`, C28): Lato semibold, 40 percent of the side for
    /// two initials and 50 percent for one.
    package static func monogram(side: CGFloat, initials: MonogramInitialCount) -> NSFont {
        font(size: side * initials.share, weight: .semibold, design: .standard, slant: .upright)
    }

    /// An emoji monogram's size: 55 percent of the tile (2.2 `monogram`).
    package static let monogramEmojiShare: CGFloat = 0.55

    /// Apple Color Emoji at `size`, for an emoji drawn on its own (an emoji monogram).
    package static func emoji(size: CGFloat) -> NSFont {
        Typeface.emoji(size: size) as NSFont
    }

    /// A secure field's bullets on the sign-in and first-run pages: the system font, whose bullets AppKit's secure cell
    /// and secure field editor draw on the line's centre (Lato's sit off it; measured at 2x, `SetupFieldCentringTests`),
    /// at 16 pt, the size of Lato's 18 pt bullets.
    package static var setupSecret: NSFont { NSFont.systemFont(ofSize: 16) }
    /// A secure field's bullets in Settings: the system font at 13 pt, the size of Lato's 15 pt bullets.
    package static var prefsSecret: NSFont { NSFont.systemFont(ofSize: 13) }

    /// Lato (or Roboto Mono for `.monospaced`) of a size, weight, design and slant. Roboto Mono has one weight and no italic.
    package static func font(size: CGFloat, weight: LatoWeight, design: FontDesign, slant: LatoSlant = .upright) -> NSFont {
        let font: CTFont =
            switch design {
            case .standard: Typeface.font(weight: weight, slant: slant, size: size)
            case .monospaced: Typeface.monospaced(size: size)
            case .monospacedDigits: Typeface.tabularDigits(weight: weight, size: size)
            }
        return font as NSFont
    }
}

/// How many initials a monogram shows, which sets its type size (2.2 `monogram`).
nonisolated package enum MonogramInitialCount: Sendable, Hashable, CaseIterable {
    /// One initial: rooms and spaces, and people below 28 pt.
    case one
    /// Two initials: people at 28 pt and above.
    case two

    /// The share of the tile's side the type takes.
    package var share: CGFloat {
        switch self {
        case .one: 0.5
        case .two: 0.4
        }
    }
}
