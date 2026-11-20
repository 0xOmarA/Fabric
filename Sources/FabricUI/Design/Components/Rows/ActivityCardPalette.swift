package import FabricComponents

/// The app's existing neutral roles for activity cards.
extension ActivityCard.Palette {
    /// The existing neutral card roles used by Threads, Mentions and the search surface.
    package static func fabric(contrast: ContrastSetting = .standard) -> Self {
        let fill = FabricColor.color(.fixed(.resultCard), contrast: contrast)
        let border = FabricColor.color(.fixed(.resultCardEdge), contrast: contrast)
        let hover = FabricColor.color(.fixed(.rowHover), contrast: contrast)
        let selection = FabricColor.color(.fixed(.selectedCardTint), contrast: contrast)
        let focus = FabricColor.color(.fixed(.focusRing), contrast: contrast)
        let unread = FabricColor.color(.fixed(.threadsUnreadTint), contrast: contrast)
        return Self(fill: fill, border: border, hover: hover, selection: selection, focus: focus, unread: unread)
    }
}
