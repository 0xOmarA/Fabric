package import AppKit
package import FabricComponents
internal import FabricTextLayout

/// Slack's small outlined button under the sidebar's empty find ("Search …", `c-button--outline c-button--small`,
/// measured on the reference Slack, 2026-12-05): 28 pt tall with 4 pt corners and 12 pt of padding inside its 1 pt
/// edge, the 13 pt bold title in `listButtonText` on `cardBackground` inside a 1 pt `listButtonEdge`. Hovered or pressed
/// it fills `listButtonHover`, Slack's secondary base, which in dark is its resting fill. The medium size is Slack's
/// `c-button--outline c-button--medium` (an empty Drafts & sent page's New Message): 36 pt tall with 8 pt corners and
/// a 15 pt bold title. The danger look is Slack's `c-button--danger` (the Drafts & sent page's Delete): no edge, the
/// `dangerButton` fill and a white title, darkened as Slack's hover and press tints multiply it, and while disabled `dangerButtonDisabled` under `dangerButtonDisabledText`. A
/// `leadingGlyph` draws before the title in its ink, as Slack's pencil before the page's Edit.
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
        /// The room on each side of the title, Slack's padding and border; the medium one's rounded-up width lands on them.
        var padding: CGFloat { self == .small ? SidebarOutlinedButton.padding + SidebarOutlinedButton.edge : 12.5 }
    }

    /// Slack's looks of the button.
    package enum Look {
        /// `c-button--outline`.
        case outline
        /// `c-button--danger`: no edge.
        case danger
    }

    /// The room on each side of the title, inside the edge.
    package static let padding: CGFloat = 12
    /// The edge's width.
    package static let edge: CGFloat = 1

    /// Hover follows the button's own click target.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click acts.
    package let pointerHand = PointerHand()

    /// A button titled `title` at `size` in `look`.
    package init(title: String, size: Size = .small, look: Look = .outline) {
        let edge = InsideEdgeLayer()
        let padding = look == .danger ? Self.padding : size.padding
        super.init(
            .title(title, size.font),
            metrics: ContentButtonMetrics(height: size.height, radius: size.radius, padding: padding, outlineWidth: look == .danger ? 0 : Self.edge),
            edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(look == .danger ? Self.dangerPalette : Self.palette))
        setVoiceOverLabel(title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// A square button showing `icon` alone, named `label`, at `size`.
    package init(icon: NSImage?, label: String, size: Size = .medium) {
        let edge = InsideEdgeLayer()
        super.init(
            .icon(icon, label),
            metrics: ContentButtonMetrics(height: size.height, radius: size.radius, padding: 0, outlineWidth: Self.edge, fixedWidth: size.height),
            edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(Self.palette))
        setVoiceOverLabel(label)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The list builds the button in code.
    package required init?(coder: NSCoder) { nil }

    /// The cell that draws a disabled danger title in its own ink, not dimmed again.
    override package class var cellClass: AnyClass? {
        get { ContentButtonCell.self }
        set {}
    }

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

    /// Slack's red, darker hovered and pressed, under a white title; its quiet grey while disabled.
    private static func dangerPalette(_ native: NSAppearance, _ state: ButtonFaceState, _ enabled: Bool) -> ContentButtonColours {
        let appearance = DesignAppearance(native)
        guard enabled else {
            return ContentButtonColours(
                fill: FabricColor.resolved(.dangerButtonDisabled, in: appearance).color,
                ink: FabricColor.resolved(.dangerButtonDisabledText, in: appearance).color, keepsInkWhenDisabled: true)
        }
        let base = FabricColor.resolved(.dangerButton, in: appearance).color
        let fill: NSColor =
            switch state {
            case .rest: base
            case .hovered: multiplied(base, by: NSColor(srgbRed: 0x59 / 255, green: 0, blue: 0x0F / 255, alpha: 0x17 / 255))
            case .pressed: multiplied(base, by: NSColor(srgbRed: 0x59 / 255, green: 0, blue: 0x0F / 255, alpha: 0x38 / 255))
            }
        return ContentButtonColours(fill: fill, ink: FabricColor.resolved(.onPrimary, in: appearance).color)
    }

    /// `base` under `tint` laid on by multiplying, as Slack's interaction tints blend.
    private static func multiplied(_ base: NSColor, by tint: NSColor) -> NSColor {
        guard let base = base.usingColorSpace(.sRGB), let tint = tint.usingColorSpace(.sRGB) else { return base }
        let a = tint.alphaComponent
        func channel(_ b: CGFloat, _ t: CGFloat) -> CGFloat { b * (1 - a + a * t) }
        return NSColor(
            srgbRed: channel(base.redComponent, tint.redComponent), green: channel(base.greenComponent, tint.greenComponent),
            blue: channel(base.blueComponent, tint.blueComponent), alpha: base.alphaComponent)
    }
}
