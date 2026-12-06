package import AppKit
package import FabricComponents
package import FabricRichText
internal import FabricStrings

/// A paragraph's style in the message box's Paragraph menu, as Slack offers it: plain, or a heading in one of three
/// sizes.
nonisolated package enum ComposerParagraphStyle: Int, Sendable, CaseIterable {
    /// A plain paragraph.
    case paragraph
    /// Big heading, an `h1`.
    case bigHeading
    /// Medium heading, an `h2`.
    case mediumHeading
    /// Small heading, an `h3`.
    case smallHeading

    /// The style of a paragraph with `heading`; a smaller heading than the menu offers reads as Small heading.
    package init(heading: HeadingLevel?) {
        switch heading {
        case .none: self = .paragraph
        case .one: self = .bigHeading
        case .two: self = .mediumHeading
        case .three, .four, .five, .six: self = .smallHeading
        }
    }

    /// The heading level, nil for a plain paragraph.
    package var heading: HeadingLevel? {
        switch self {
        case .paragraph: nil
        case .bigHeading: .one
        case .mediumHeading: .two
        case .smallHeading: .three
        }
    }

    /// The menu item's name, Slack's.
    @MainActor
    package var title: String {
        switch self {
        case .paragraph: L10n.composerParagraphStyleParagraph()
        case .bigHeading: L10n.composerParagraphStyleBigHeading()
        case .mediumHeading: L10n.composerParagraphStyleMediumHeading()
        case .smallHeading: L10n.composerParagraphStyleSmallHeading()
        }
    }

    /// The bar cell's art: the pilcrow, or the heading's H and number, before the chevron.
    package var cell: ComposerParagraphSymbols.Symbol {
        switch self {
        case .paragraph: .cell
        case .bigHeading: .cellHeading1
        case .mediumHeading: .cellHeading2
        case .smallHeading: .cellHeading3
        }
    }

    /// The menu item's glyph: a pilcrow, or an H with the heading's number.
    @MainActor
    package var glyph: NSImage {
        switch self {
        case .paragraph: ComposerParagraphSymbols.image(.paragraph)
        case .bigHeading: ComposerParagraphSymbols.image(.heading1)
        case .mediumHeading: ComposerParagraphSymbols.image(.heading2)
        case .smallHeading: ComposerParagraphSymbols.image(.heading3)
        }
    }
}
