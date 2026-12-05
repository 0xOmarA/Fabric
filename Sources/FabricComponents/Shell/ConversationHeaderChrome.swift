package import AppKit

/// The labels, rules and fitting tokens of the C35 conversation header.
package final class ConversationHeaderChrome: NSView {
    /// Width at which the people capsule shows just the count.
    package static let peopleCountOnlyWidth: CGFloat = 420
    /// Each compact tab's visible and reachable box.
    package static let compactTabSide: CGFloat = 28
    /// Clear space after the title and its chevron.
    package static let titleGap: CGFloat = 12
    /// The name width the trailing controls leave before any of them steps aside (A148): first the people capsule shows
    /// just its count, then the find button leaves (Find in Conversation stays in More and on ⌘F).
    package static let nameFloor: CGFloat = 160
    /// The room a long name leaves the topic beside it (C-414), down to the name's own floor: a room whose name fills the
    /// header still shows the start of its topic, as one with a short name does.
    package static let topicReserve: CGFloat = 160
    /// The narrowest card that shows a topic at all.
    package static let topicCardMinimum: CGFloat = 600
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

    /// Dividers are built in code.
    package required init?(coder: NSCoder) { nil }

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

    /// A vertical form of the system ellipsis for the header's More control.
    package static func upright(_ dots: NSImage) -> NSImage {
        let size = NSSize(width: dots.size.height, height: dots.size.width)
        let upright = NSImage(size: size, flipped: false) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: .pi / 2)
            dots.draw(in: CGRect(x: -dots.size.width / 2, y: -dots.size.height / 2, width: dots.size.width, height: dots.size.height))
            return true
        }
        upright.isTemplate = true
        return upright
    }
}
