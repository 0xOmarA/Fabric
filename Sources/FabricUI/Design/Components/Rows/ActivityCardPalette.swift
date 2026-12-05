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

    /// The cards of the Threads tab and the Threads page, as Slack's Threads view draws them: the conversation's own
    /// background on a lighter field (`threadsField`), with Slack's edge (the reference Slack, 2026-12-05).
    package static func threads(contrast: ContrastSetting = .standard) -> Self {
        Self(
            fill: FabricColor.color(.fixed(.cardBackground), contrast: contrast), border: FabricColor.color(.fixed(.threadsCardEdge), contrast: contrast),
            hover: FabricColor.color(.fixed(.rowHover), contrast: contrast), selection: FabricColor.color(.fixed(.selectedCardTint), contrast: contrast),
            focus: FabricColor.color(.fixed(.focusRing), contrast: contrast), unread: FabricColor.color(.fixed(.threadsUnreadTint), contrast: contrast))
    }
}
