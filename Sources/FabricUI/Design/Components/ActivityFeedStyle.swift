package import AppKit
package import FabricComponents

extension ActivityFeedStyle {
    /// The feed uses the same card, text, hover and selected surface roles as the surrounding Fabric window.
    package static func fabric(contrast: ContrastSetting, textScale: CGFloat) -> ActivityFeedStyle {
        ActivityFeedStyle(
            surface: FabricColor.color(.fixed(.cardBackground), contrast: contrast),
            ink: FabricColor.color(.fixed(.bodyText), contrast: contrast),
            metadata: FabricColor.color(.fixed(.metaText), contrast: contrast),
            border: FabricColor.color(.fixed(.hairline), contrast: contrast),
            accent: FabricColor.color(.fixed(.accent), contrast: contrast),
            selection: FabricColor.color(.fixed(.selectedCardTint), contrast: contrast),
            hover: FabricColor.color(.fixed(.rowHover), contrast: contrast),
            baseFont: .systemFont(ofSize: 14),
            headingFont: .systemFont(ofSize: 20, weight: .bold),
            scale: textScale)
    }
}
