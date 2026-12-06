package import AppKit
internal import FabricTextLayout

/// A role's size, weight, design, slant, scaling, line limit, line height and kern (DESIGN.md 2.2).
nonisolated package struct TextStyle: Sendable, Hashable {
    /// The size at the default text size and the medium sidebar size.
    package let pointSize: CGFloat
    /// The weight.
    package let weight: FontWeight
    /// The typeface design.
    package let design: FontDesign
    /// Upright or italic.
    package let slant: FontSlant
    /// What the size follows: nothing, `TranscriptScale` ("× s" yes) or `ListSize` ("list").
    package let scaling: TextScaling
    /// How many lines the role may take.
    package let lines: LineLimit
    /// The paragraph's exact line height, or the font's own.
    package let lineHeight: LineHeight
    /// The kern: Lato is set at its own tracking, as Slack sets it, so no role sets one now.
    package let kern: TextKern

    /// A style; most roles are the standard design, upright, fixed, unlimited, natural line height and system kern.
    package init(
        _ pointSize: CGFloat, _ weight: FontWeight, design: FontDesign = .standard, slant: FontSlant = .upright,
        scaling: TextScaling = .fixed, lines: LineLimit = .unlimited, lineHeight: LineHeight = .natural, kern: TextKern = .system
    ) {
        self.pointSize = pointSize
        self.weight = weight
        self.design = design
        self.slant = slant
        self.scaling = scaling
        self.lines = lines
        self.lineHeight = lineHeight
        self.kern = kern
    }

    /// The size at `scale` and `list`: "× s" roles multiply by the scale's factor and round to 0.5 pt; "list" roles
    /// take their small or large value; fixed roles ignore both.
    package func pointSize(at scale: TranscriptScale = .standard, list: ListSize = .medium) -> CGFloat {
        scaling.size(pointSize, scale: scale, list: list)
    }

    /// The exact line height at `scale`, multiplied by the factor and rounded to 0.5 pt for "× s" roles; nil for the
    /// font's own line height.
    package func lineHeight(at scale: TranscriptScale = .standard) -> CGFloat? {
        guard case .exact(let height) = lineHeight else {
            return nil
        }
        guard case .transcript = scaling else {
            return height
        }
        return TextScaling.roundedToHalf(height * scale.factor)
    }
}

/// What a text role's size follows (2.2's "× s" column).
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
            switch list {
            case .small: small
            case .medium: medium
            case .large: large
            }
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

/// The weights Fabric uses (2.2: Lato's Regular to Black, nothing lighter).
nonisolated package enum FontWeight: String, Sendable, Hashable, CaseIterable {
    /// Regular: body and secondary text.
    case regular
    /// Medium: only `mentionOther`, `headerTabCount` and the typed search query.
    case medium
    /// Semibold: tabs, counts.
    case semibold
    /// Bold: section headers, the date pill, card titles.
    case bold
    /// Heavy: only `introTitle` and the rail's tile initials.
    case heavy
    /// Black: Slack's sender names, the conversation and workspace titles and unread rows.
    case black

    /// The AppKit weight.
    package var appKit: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
    }

    /// Lato's weight.
    var lato: LatoWeight {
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

/// The typeface designs Fabric uses (principle 19): Lato, Slack's face, for text and Roboto Mono, Slack's code face, for
/// code.
nonisolated package enum FontDesign: Sendable, Hashable, CaseIterable {
    /// Lato.
    case standard
    /// Roboto Mono: code, View Source, the recovery key.
    case monospaced
    /// Lato with tabular digits: times and counts, so columns align and changing digits never jump.
    case monospacedDigits
    /// Lato with tabular digits: the verification numbers (SF Pro Rounded until Fabric took Slack's face).
    case rounded
}

/// Upright or italic; italic only for emotes, decryption placeholders and formatting the sender wrote (2.2).
nonisolated package enum FontSlant: Sendable, Hashable, CaseIterable {
    /// Upright.
    case upright
    /// Italic: Lato Italic, or Lato Bold Italic from bold up.
    case italic
}

/// How many lines a role may wrap to; past it the text truncates at the tail with the full text in the tooltip.
nonisolated package enum LineLimit: Sendable, Hashable {
    /// As many as the text needs.
    case unlimited
    /// At most this many.
    case atMost(Int)
}

/// A role's line height (2.2: exact where the table gives one, else the font's default).
nonisolated package enum LineHeight: Sendable, Hashable {
    /// The font's own line height.
    case natural
    /// The paragraph's minimum and maximum line height, in points at the default text size.
    case exact(CGFloat)
}

/// A role's kern (2.2: none since Fabric took Lato; the case stays for a role that needs one).
nonisolated package enum TextKern: Sendable, Hashable {
    /// The system's tracking for the size.
    case system
    /// This many points between characters.
    case points(CGFloat)
}

/// The colour a role's text takes, from 2.2's colour column.
nonisolated package enum TextColour: Sendable, Hashable {
    /// A colour role.
    case role(PaintRole)
    /// Text on Liquid Glass: the system label colours (2.9.7 rule 7).
    case glass
    /// The system draws the text in its own colour (the in-call item).
    case system
    /// Emoji keep their own colours.
    case inherent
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

    /// The text attributes of `role`: its font, its exact line height and its kern, for attributed strings.
    package static func attributes(_ role: TextRole, scale: TranscriptScale = .standard, list: ListSize = .medium) -> [NSAttributedString.Key: Any] {
        let style = role.style
        var attributes: [NSAttributedString.Key: Any] = [.font: font(role, scale: scale, list: list)]
        if let height = style.lineHeight(at: scale) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            attributes[.paragraphStyle] = paragraph
        }
        if case .points(let kern) = style.kern {
            attributes[.kern] = kern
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

    /// The side from which a person's monogram shows two initials (2.2: "two initials at 28 pt and above").
    package static let monogramTwoInitialsFrom: CGFloat = 28

    /// Apple Color Emoji at `size`, for an emoji drawn on its own (an emoji monogram).
    package static func emoji(size: CGFloat) -> NSFont {
        Typeface.emoji(size: size) as NSFont
    }

    /// The native default text font for the keyboard command reference window.
    package static var referenceText: NSFont {
        NSFont.userFont(ofSize: 0) ?? .systemFont(ofSize: NSFont.systemFontSize)
    }

    /// A secure field's bullets on the sign-in and first-run pages: the system font, whose bullets AppKit's secure cell
    /// and secure field editor draw on the line's centre (Lato's sit off it; measured at 2x, `SetupFieldCentringTests`),
    /// at 16 pt, the size of Lato's 18 pt bullets.
    package static var setupSecret: NSFont { NSFont.systemFont(ofSize: 16) }
    /// A secure field's bullets in Settings: the system font at 13 pt, the size of Lato's 15 pt bullets.
    package static var prefsSecret: NSFont { NSFont.systemFont(ofSize: 13) }

    /// Lato (or Roboto Mono for `.monospaced`) of a size, weight, design and slant. Roboto Mono has one weight and no italic.
    package static func font(size: CGFloat, weight: FontWeight, design: FontDesign, slant: FontSlant = .upright) -> NSFont {
        let font: CTFont =
            switch design {
            case .standard: Typeface.font(weight: weight.lato, slant: slant == .italic ? .italic : .upright, size: size)
            case .monospaced: Typeface.monospaced(size: size)
            case .monospacedDigits, .rounded: Typeface.tabularDigits(weight: weight.lato, size: size)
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
