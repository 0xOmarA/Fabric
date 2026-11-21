package import AppKit

/// Read-only details text can be selected with the pointer and leaves the tab order to the card's actions.
package final class DetailsSelectableLabel: NSTextField {
    /// AppKit still permits pointer selection without adding a keyboard stop.
    override package var canBecomeKeyView: Bool { false }
}
