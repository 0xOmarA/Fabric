package import AppKit
package import FabricComponents

/// The transparent C67 secondary action for the results page's empty and retry states.
package final class SearchOutlinedButton: ContentButtonView, PointerHoverable {
    /// Hover follows the rendered button's actual click target.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()

    /// Builds the shared secondary action with the search surface visible through its resting face.
    init(height: CGFloat? = nil, radius: CGFloat? = nil, image: NSImage? = nil) {
        let style = ContentButtonStyle.outlined
        let edge = InsideEdgeLayer()
        super.init(
            .title("", style.font),
            metrics: .init(height: height ?? style.height, radius: radius ?? style.radius, padding: style.padding, outlineWidth: SearchPageControlMetrics.outline),
            edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(Self.palette))
        if let image {
            self.image = image
            imagePosition = .imageLeft
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The page owns this button's action.
    package required init?(coder: NSCoder) { nil }

    /// Updates the fitted title and the outline together.
    func showTitle(_ title: String) {
        self.title = title
        setColours(Self.palette)
        invalidateIntrinsicContentSize()
    }

    /// Feeds the shared face from the window's pointer reach.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The search surface supplies the background at rest and uses the ordinary secondary pressed face.
    private static func palette(_ appearance: NSAppearance, _ state: ButtonFaceState, _ enabled: Bool) -> ContentButtonColours {
        let display = DesignAppearance(appearance)
        let fill = state == .rest ? nil : ContentButtonLook.fill(of: .outlined, in: ContentButtonState(state), appearance: display)
        return ContentButtonColours(
            fill: fill,
            ink: FabricColor.resolved(enabled ? .bodyText : .metaText, in: display).color,
            edge: FabricColor.resolved(.controlEdge, in: display).color)
    }
}
