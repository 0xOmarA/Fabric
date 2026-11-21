internal import AppKit

/// The profile title row's Back glyph, Close glyph and Back face.
nonisolated enum DetailsHeaderTokens {
    /// The chevron in the pushed page's Back control.
    static let backGlyph: CGFloat = 13
    /// The xmark in the glass circle.
    static let profileCloseGlyph: CGFloat = 12.5
    /// The Back button's hover face.
    static let profileBackRadius: CGFloat = 6
}

extension DetailsType {
    /// The profile panel's title in DESIGN §3.13.3.
    static var panelTitle: NSFont { FabricFont.font(size: 17, weight: .bold, design: .standard) }
    /// The conversation link or label below the profile title.
    static var panelContext: NSFont { FabricFont.font(size: 12.5, weight: .regular, design: .standard) }
}
