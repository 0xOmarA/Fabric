package import AppKit
package import FabricComponents
internal import FabricTextLayout

/// The measured C64 link action for Clear Filters, the sort and Show more.
package final class SearchPageLink: SearchResultLinkButton {
    /// How the action reads: a bold link (the sort, Clear Filters) or quiet grey words (a card's Show more).
    package enum Style {
        case link
        case quiet
    }

    /// Supplies C64's link typography, ink and Slack's caret to the native result action.
    package init(style: Style = .link) {
        super.init(
            metrics: .init(height: SearchPageMetrics.metaLine, disclosureGap: SearchPageMetrics.chipMenuGap, disclosureWidth: SearchPageMetrics.chipTrailingSide),
            font: { FabricFont.font(size: $0, weight: style == .link ? .bold : .regular, design: .standard) },
            ink: { FabricColor.resolved(style == .link ? .link : .metaText, in: DesignAppearance($0)).color },
            marker: { ink in SlackGlyphTint.image(.caretDown, side: SearchPageMetrics.chipTrailingSide, ink: ink) })
    }

    /// The page provides the action's styling.
    package required init?(coder: NSCoder) { nil }
}

/// Slack's glyphs drawn in one ink.
@MainActor
enum SlackGlyphTint {
    /// `glyph` `side` points square in `ink`.
    static func image(_ glyph: IconOutline, side: CGFloat, ink: NSColor) -> NSImage {
        let template = glyph.image(side: side)
        return NSImage(size: template.size, flipped: false) { rect in
            template.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
