package import AppKit

/// The labels, rules and fitting tokens of the C35 conversation header.
package final class ConversationHeaderChrome: ProgrammaticView {
    /// Width at which the people capsule shows just the count.
    package static let peopleCountOnlyWidth: CGFloat = 420
    /// Each compact tab's visible and reachable box.
    package static let compactTabSide: CGFloat = 28
    /// Clear space after the title.
    package static let titleGap: CGFloat = 12
    /// The name width the trailing controls leave before any of them steps aside (A148): first the people capsule shows
    /// just its count, then the find button leaves (Find in Conversation stays in More and on ⌘F).
    package static let nameFloor: CGFloat = 160
    /// The name width that a visible privacy badge must leave.
    package static let minimumNameForBadge: CGFloat = 120
    /// Radius of the title hover treatment.
    package static let titleHover = InteractionGeometry(radius: 6, continuous: false)
    /// Leading space inside the facepile button: Slack's `p-avatar_stack--details` pads 3 pt.
    package static let peopleLeading: CGFloat = 3
    /// Space between the portraits and the count: Slack's count starts 8 pt after its avatar.
    package static let peopleGap: CGFloat = 8
    /// Trailing space inside the facepile button: the count's 8 pt end padding.
    package static let peopleTrailing: CGFloat = 8
    /// Thickness of the divider and call outline.
    package static let line: CGFloat = 1
    /// The active call's divider is one step darker than its fill.
    private static let dividerShade: CGFloat = 0.12

    /// A divider with no action or accessibility element.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    /// A label placed by the header's layout.
    package static func label(_ text: String = "") -> NSTextField { NSTextField(labelWithString: text) }

    /// An icon placed by the header's layout.
    package static func symbol() -> NSImageView { NSImageView() }

    /// The title or count in its measured face and semantic ink.
    package static func text(_ string: String, font: NSFont, colour: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: colour])
    }

    /// Draws the count in its own typography beside the tab label.
    package static func tabTitle(
        _ label: String, font: NSFont, colour: NSColor, count: String?, countFont: NSFont, countColour: NSColor
    ) -> NSAttributedString {
        let title = NSMutableAttributedString(attributedString: text(label, font: font, colour: colour))
        if let count { title.append(text("\u{2009}" + count, font: countFont, colour: countColour)) }
        return title
    }

    /// Applies one material to the divider.
    package func show(_ colour: NSColor) { layer?.backgroundColor = colour.cgColor }

    /// The call separator's colour when the call is active.
    package static func shadedDivider(_ fill: NSColor) -> NSColor {
        fill.blended(withFraction: dividerShade, of: .black) ?? fill
    }
}
