import AppKit

/// FabricDesignTests' unsafe island (BB 1.6): AppKit declares a view's key-view links and a text view's storage as
/// `assign` properties, which Swift imports as `unowned(unsafe)`, and `NSAttributedString` hands out its attribute
/// runs only through a block with a stop pointer; strict memory safety refuses both outside an island. The sidecar
/// records each view's next key view and the runs of text it draws (DESIGN.md 5.4 step 6), so these reads, and the one
/// write a fixture makes to build a key-view loop, happen here and nowhere else.
@MainActor
enum ViewTreeIsland {
    /// `view.nextKeyView`.
    static func nextKeyView(of view: NSView) -> NSView? {
        unsafe view.nextKeyView
    }

    /// Sets `view.nextKeyView` to `next`.
    static func setNextKeyView(of view: NSView, to next: NSView) {
        unsafe view.nextKeyView = next
    }

    /// `text.textStorage`.
    static func textStorage(of text: NSTextView) -> NSTextStorage? {
        unsafe text.textStorage
    }

    /// The runs of `string` with their font and foreground colour.
    static func attributeRuns(of string: NSAttributedString) -> [AttributeRun] {
        var runs: [AttributeRun] = []
        let whole = NSRange(location: 0, length: string.length)
        unsafe string.enumerateAttributes(in: whole) { attributes, range, _ in
            runs.append(
                AttributeRun(
                    text: (string.string as NSString).substring(with: range), font: attributes[.font] as? NSFont,
                    colour: attributes[.foregroundColor] as? NSColor))
        }
        return runs
    }
}

/// One attribute run of drawn text.
struct AttributeRun {
    /// The run's text.
    let text: String
    /// Its font, when it names one.
    let font: NSFont?
    /// Its foreground colour, when it names one.
    let colour: NSColor?
}
