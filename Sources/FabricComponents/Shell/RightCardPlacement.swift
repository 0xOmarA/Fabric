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

extension RightCardPlacement {
    /// The split view of the main window (DESIGN.md 3.3.3, 2.9.6): a clear divider 0 pt thick whose drag area covers the
    /// 8 pt gutter, so the field shows between the list pane and the cards and nothing of the divider is drawn.
    package final class ClearSplitView: NSSplitView {
        /// Whether AppKit is tracking a mouse gesture in the split view.
        package private(set) var isTrackingDivider = false
        /// Called after AppKit finishes tracking the gesture.
        package var dividerTrackingEnded: () -> Void = {}

        /// The keyboard stop of the sidebar's divider, which Accessibility reads among the split's children (K7).
        package weak var dividerStop: NSView?

        /// The split's children for Accessibility, the sidebar divider's stop with them while it shows.
        override package func accessibilityChildren() -> [Any]? {
            let own = super.accessibilityChildren() ?? []
            guard let dividerStop, !dividerStop.isHidden else {
                return own
            }
            return own + [dividerStop]
        }

        /// The divider takes no width: the gutters are the cards' insets.
        override package var dividerThickness: CGFloat {
            0
        }

        /// Nothing is drawn for a divider.
        override package func drawDivider(in rect: NSRect) {}

        /// Lets AppKit track the divider, then saves the width reached by the drag.
        override package func mouseDown(with event: NSEvent) {
            isTrackingDivider = true
            super.mouseDown(with: event)
            isTrackingDivider = false
            dividerTrackingEnded()
        }
    }
}
