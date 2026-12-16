internal import AppKit
package import FabricComponents

/// The sidebar's unread messages and empty state.
@MainActor
package enum SidebarActivityState {
    /// The unread card resolves its roles again when the window changes appearance.
    package static func unreadRow(contrast: ContrastSetting = .standard) -> ActivityMentionCard {
        ActivityMentionCard { effectiveAppearance in
            let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
            let displayContrast = ContrastSetting(appearance)
            return ActivityMentionCard.Style(
                contextFont: FabricFont.font(.mentionsRowContext),
                senderFont: FabricFont.font(.mentionsRowName, list: .small),
                excerptFont: FabricFont.font(.mentionsRowMessage),
                contextInk: FabricColor.color(.fixed(.metaText), contrast: displayContrast),
                senderInk: FabricColor.color(.fixed(.nameText), contrast: displayContrast),
                excerptInk: FabricColor.color(.fixed(.bodyText), contrast: displayContrast),
                palette: .fabric(contrast: displayContrast),
                mentionInk: FabricColor.color(.fixed(.mentionSelfText), contrast: displayContrast),
                mentionFill: FabricColor.color(.fixed(.mentionSelfFill), contrast: displayContrast),
                unknownFill: FabricColor.resolved(.skeleton, in: appearance).color)
        }
    }

    /// An empty list with the rail's at symbol and neutral palette.
    package static func empty(title: String, body: String, appearance: DesignAppearance) -> ContentStateView {
        let image = FabricSymbol.image(SymbolUse(.at, MetricToken.listEmptySymbol.numbers[0])) ?? NSImage()
        let mark = NSImageView(image: image)
        mark.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: ContrastSetting(appearance))
        let heading = stateLabel(title, role: .listEmptyTitle, colour: .fixed(.nameText), appearance: appearance, lines: 1)
        let detail = stateLabel(ContentStateView.keepingLastWordsTogether(body), role: .listEmptyBody, colour: .fixed(.metaText), appearance: appearance)
        return ContentStateView(placement: .sidebar, spokenText: title + ", " + body, illustration: mark, heading: heading, details: [detail])
    }
}
