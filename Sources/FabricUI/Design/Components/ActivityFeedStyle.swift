package import AppKit
package import FabricComponents

extension ActivityFeedStyle {
    /// The feed uses the same card, text, hover and selected surface roles as the surrounding Fabric window.
    package static func fabric(contrast: ContrastSetting, textScale: CGFloat) -> ActivityFeedStyle {
        func scaled(_ role: TextRole) -> NSFont {
            let font = FabricFont.font(role)
            return NSFontManager.shared.convert(font, toSize: font.pointSize * textScale)
        }
        return ActivityFeedStyle(
            surface: FabricColor.color(.fixed(.cardBackground), contrast: contrast),
            ink: FabricColor.color(.fixed(.bodyText), contrast: contrast),
            metadata: FabricColor.color(.fixed(.metaText), contrast: contrast),
            border: FabricColor.color(.fixed(.hairline), contrast: contrast),
            accent: FabricColor.color(.fixed(.accent), contrast: contrast),
            selection: FabricColor.color(.fixed(.selectedCardTint), contrast: contrast),
            hover: FabricColor.color(.fixed(.rowHover), contrast: contrast),
            baseFont: FabricFont.font(.messageBody),
            headingFont: FabricFont.font(.headerTitle),
            scale: textScale,
            senderFont: scaled(.senderName),
            messageFont: scaled(.messageBody),
            timeFont: scaled(.messageTime),
            tabUnderline: FabricColor.color(ThemeColourRole.tabUnderline))
    }
}
