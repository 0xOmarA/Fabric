package import AppKit
package import FabricComponents

/// Slack's small outlined button under the sidebar's empty find ("Search …", `c-button--outline c-button--small`,
/// measured on the reference Slack, 2026-12-05): 28 pt tall with 4 pt corners and 12 pt of padding, the 13 pt bold
/// title in `listButtonText` on `cardBackground` inside a 1 pt `listButtonEdge`. Hovered or pressed it fills
/// `listButtonHover`, Slack's secondary base, which in dark is its resting fill. The medium size is Slack's
/// `c-button--outline c-button--medium` (an empty Drafts & sent page's New Message): 36 pt tall with 8 pt corners and
/// a 15 pt bold title.
///
/// ```swift
/// let search = SidebarOutlinedButton(title: "Search localhost")
/// search.target = self
/// search.action = #selector(searchForFind(_:))
/// ```
package final class SidebarOutlinedButton: ContentButtonView, PointerHoverable {
    /// Slack's sizes of the button.
    package enum Size {
        /// `c-button--small`: the sidebar's.
        case small
        /// `c-button--medium`: a page's empty state.
        case medium

        /// The button's height.
        var height: CGFloat { self == .small ? 28 : 36 }
        /// The corners.
        var radius: CGFloat { self == .small ? 4 : 8 }
        /// The title's font.
        @MainActor var font: NSFont { FabricFont.font(size: self == .small ? 13 : 15, weight: .bold, design: .standard) }
        /// The room on each side of the title; the medium one's rounded-up width lands on Slack's padding and border.
        var padding: CGFloat { self == .small ? SidebarOutlinedButton.padding : 12.5 }
    }

    /// The room on each side of the title.
    package static let padding: CGFloat = 12
    /// The edge's width.
    package static let edge: CGFloat = 1

    /// Hover follows the button's own click target.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click acts.
    package let pointerHand = PointerHand()

    /// A button titled `title` at `size`.
    package init(title: String, size: Size = .small) {
        let edge = InsideEdgeLayer()
        super.init(
            .title(title, size.font),
            metrics: ContentButtonMetrics(height: size.height, radius: size.radius, padding: size.padding, outlineWidth: Self.edge),
            edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(Self.palette))
        setVoiceOverLabel(title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The list builds the button in code.
    package required init?(coder: NSCoder) { nil }

    /// Feeds the face from the window's pointer reach.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The resting fill, or Slack's secondary base while hovered or pressed; the title and edge in every state.
    private static func palette(_ native: NSAppearance, _ state: ButtonFaceState, _ enabled: Bool) -> ContentButtonColours {
        let appearance = DesignAppearance(native)
        return ContentButtonColours(
            fill: FabricColor.resolved(state == .rest ? .cardBackground : .listButtonHover, in: appearance).color,
            ink: FabricColor.resolved(.listButtonText, in: appearance).color,
            edge: FabricColor.resolved(.listButtonEdge, in: appearance).color)
    }
}
