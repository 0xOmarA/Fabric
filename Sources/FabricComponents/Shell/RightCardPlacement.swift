package import AppKit

/// The width at which the trailing card and the conversation can share the same split.
nonisolated package struct RightCardPlacement {
    /// The space the conversation needs beside the card.
    package let conversationMinimum: CGFloat
    /// The card's minimum beside the conversation.
    package let cardMinimum: CGFloat
    /// The inset after the trailing card.
    package let gutter: CGFloat

    /// The split's current pane minima and trailing inset.
    package init(conversationMinimum: CGFloat, cardMinimum: CGFloat, gutter: CGFloat) {
        self.conversationMinimum = conversationMinimum
        self.cardMinimum = cardMinimum
        self.gutter = gutter
    }

    /// Returns whether the two panes fit after the list or search results keep their minimum space.
    package func fitsBesideConversation(in width: CGFloat, preceding: CGFloat) -> Bool {
        width >= preceding + conversationMinimum + cardMinimum + gutter
    }
}
