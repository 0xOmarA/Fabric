import AppKit

/// FabricComponentsTests' unsafe island (BB 1.6): the centring check reads where a field editor stands its insertion
/// point, as it tells an input method, through `firstRect(forCharacterRange:actualRange:)`, which takes a range pointer.
/// The editors on TextKit 1 (a secure field's, the toolbar search's token editor) answer it and nothing else does; it is
/// read here and nowhere else.
///
/// Safety: the range pointer is passed as nil; the call runs on the main actor while the test holds the window, the
/// field and its editor.
@MainActor
enum CaretIsland {
    /// Where `editor` lays out the line its selection stands on, in screen coordinates; empty when it laid out none.
    static func insertionLine(of editor: NSTextView) -> NSRect {
        unsafe editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
    }
}
