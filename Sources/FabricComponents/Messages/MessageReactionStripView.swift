package import AppKit

/// Hosts native reaction controls at the positions reserved by the message's reaction layout.
package final class MessageReactionStripView: NSView {
    /// The reserved layout increases downward from the first line of reactions.
    package override var isFlipped: Bool { true }

    /// Places the mounted controls in their measured slots and mirrors them for right-to-left interfaces.
    package func arrange(_ pills: [NSView], add: NSView, layout: ReactionLayout, direction: NSUserInterfaceLayoutDirection) {
        for (view, pill) in zip(pills, layout.pills) {
            view.frame = layout.frame(pill.frame, direction: direction)
        }
        if let slot = layout.addSlot {
            add.frame = layout.frame(slot, direction: direction)
        }
    }
}
