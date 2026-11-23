package import AppKit

/// Where a wrapping form field's caret was when the field lost the keyboard, put back when the keyboard returns, as a
/// text view does: Tab back into a reason draft leaves its words unselected (B-95).
@MainActor
package struct FormCaretMemory {
    /// The selection the field had when it last lost the keyboard; nil before that.
    private var kept: NSRange?

    /// No caret remembered yet: the first time the keyboard arrives the caret goes after the text.
    package init() {}

    /// Keeps `field`'s current selection, as its editing ends.
    package mutating func remember(from field: NSTextField) {
        if let range = field.currentEditor()?.selectedRange {
            kept = range
        }
    }

    /// Puts the kept selection, or a caret after the text, in `field`'s editor, clamped to the text it holds now.
    package func restore(in field: NSTextField) {
        guard let editor = field.currentEditor() else { return }
        let length = (field.stringValue as NSString).length
        let place = kept ?? NSRange(location: length, length: 0)
        let start = min(place.location, length)
        editor.selectedRange = NSRange(location: start, length: min(place.length, length - start))
    }
}
