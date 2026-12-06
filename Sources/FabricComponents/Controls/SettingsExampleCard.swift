package import SwiftUI

/// The measured caption, outline and padding of the Settings example card (C69).
nonisolated package enum SettingsExampleCardMetrics {
    /// The continuous card corner radius.
    package static let radius: CGFloat = 8
    /// The example preview's tighter corner radius, as Slack's message example.
    package static let exampleRadius: CGFloat = 4
    /// Space inside each card edge.
    package static let padding: CGFloat = 12
    /// Space between the caption and the bordered preview.
    package static let captionGap: CGFloat = 11
    /// Space above the caption, setting it apart from the control it shows, as Slack does.
    package static let top: CGFloat = 12
    /// Space before the next Settings row.
    package static let bottom: CGFloat = 10
    /// The edge drawn inside the preview's measured frame.
    package static let outline: CGFloat = 1
}

/// The surface shared by Settings cards. The shape encloses the content at its measured height.
package struct SettingsCardSurface<Content: View>: View {
    /// Width offered by the containing Settings column.
    let maximumWidth: CGFloat
    /// Appearance-aware surface and border colours.
    let fill: Color
    /// Colour of the inside edge.
    let border: Color
    /// The corner radius.
    let radius: CGFloat
    /// The card's content before the shared insets are applied.
    private let content: Content

    /// Encloses the content in the standard Settings card.
    package init(
        maximumWidth: CGFloat, fill: Color, border: Color, radius: CGFloat = SettingsExampleCardMetrics.radius, @ViewBuilder content: () -> Content
    ) {
        self.maximumWidth = maximumWidth
        self.fill = fill
        self.border = border
        self.radius = radius
        self.content = content()
    }

    /// Applies the same insets and outline to every card.
    package var body: some View {
        let corner = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(SettingsExampleCardMetrics.padding)
            .frame(maxWidth: maximumWidth, alignment: .leading)
            .background(fill, in: corner)
            .clipShape(corner)
            .overlay(corner.strokeBorder(border, lineWidth: SettingsExampleCardMetrics.outline).allowsHitTesting(false))
    }
}

/// A captioned preview whose content uses the actual control at its current Settings value.
package struct SettingsExampleCard<Caption: View, Content: View>: View {
    /// The caption supplied by the Settings row.
    private let caption: Caption
    /// The real example control or preview.
    private let content: Content
    /// The width available to the Settings section.
    private let maximumWidth: CGFloat
    /// The card role in the current display options.
    private let fill: Color
    /// The measured inside edge's colour.
    private let border: Color

    /// Fits a caption and its preview within the section's measure.
    package init(maximumWidth: CGFloat, fill: Color, border: Color, @ViewBuilder caption: () -> Caption, @ViewBuilder content: () -> Content) {
        self.maximumWidth = maximumWidth
        self.fill = fill
        self.border = border
        self.caption = caption()
        self.content = content()
    }

    /// Gives both the fill and the edge the same measured outline.
    package var body: some View {
        VStack(alignment: .leading, spacing: SettingsExampleCardMetrics.captionGap) {
            caption
            SettingsCardSurface(maximumWidth: maximumWidth, fill: fill, border: border, radius: SettingsExampleCardMetrics.exampleRadius) { content }
        }
        .frame(maxWidth: maximumWidth, alignment: .leading)
        .padding(.top, SettingsExampleCardMetrics.top)
        .padding(.bottom, SettingsExampleCardMetrics.bottom)
    }
}
