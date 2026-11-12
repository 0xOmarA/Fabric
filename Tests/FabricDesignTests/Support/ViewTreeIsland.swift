import AppKit
import CoreText

/// FabricDesignTests' unsafe island (BB 1.6): AppKit declares a view's key-view links and a text view's storage as
/// `assign` properties, which Swift imports as `unowned(unsafe)`, and `NSAttributedString` hands out its attribute
/// runs only through a block with a stop pointer; strict memory safety refuses both outside an island. The sidecar
/// records each view's next key view and the runs of text it draws (DESIGN.md 5.4 step 6), so these reads, and the one
/// write a fixture makes to build a key-view loop, happen here and nowhere else; so do the read of a view's `assign`
/// window, the menu pictures' bitmap contexts, whose initializer takes a data pointer, the menu pictures' read of a
/// title's paragraph style, the one message that asks hosted SwiftUI for its accessibility elements
/// (`perform(_:with:)` hands back an unmanaged reference), and the text fit audit's read of where a field editor laid
/// out its line (`firstRect(forCharacterRange:actualRange:)` takes a range pointer).
///
/// Safety: the `assign` properties are read and written on the main actor while the test holds the window and every
/// view it reads or links, so none of them names a freed object; the bitmap context gets no data pointer and owns its
/// memory; the unmanaged result of `perform(_:with:)` is discarded unread; range pointers are passed as nil; and the
/// enumeration's stop pointer is never written.
@MainActor
enum ViewTreeIsland {
    /// Turns on the application's enhanced user interface, the attribute VoiceOver sets, so hosted SwiftUI builds its
    /// accessibility elements: AppKit answers the message but declares no Swift API for it.
    static func enableEnhancedUserInterface() {
        _ = unsafe NSApplication.shared.perform(NSSelectorFromString("accessibilitySetEnhancedUserInterfaceAttribute:"), with: NSNumber(value: true))
    }

    /// `view.nextKeyView`.
    static func nextKeyView(of view: NSView) -> NSView? {
        unsafe view.nextKeyView
    }

    /// Sets `view.nextKeyView` to `next`.
    static func setNextKeyView(of view: NSView, to next: NSView) {
        unsafe view.nextKeyView = next
    }

    /// The window `view` is in (`NSView.window` is imported as `unowned(unsafe)`).
    static func window(of view: NSView) -> NSWindow? {
        unsafe view.window
    }

    /// `text.textStorage`.
    static func textStorage(of text: NSTextView) -> NSTextStorage? {
        unsafe text.textStorage
    }

    /// Where `text` lays out the first line of the characters in `range`, in screen coordinates, as it tells an input
    /// method (`firstRect(forCharacterRange:actualRange:)` takes a range pointer, nil here); empty when it laid out none.
    static func firstLineRect(of text: NSTextView, range: NSRange) -> NSRect {
        unsafe text.firstRect(forCharacterRange: range, actualRange: nil)
    }

    /// An sRGB bitmap context `width` by `height` pixels that owns its memory: `CGContext`'s initializer takes a data
    /// pointer, here nil.
    nonisolated static func bitmapContext(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        return unsafe CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The paragraph style of `string`'s first character, when it names one (`attribute(_:at:effectiveRange:)` takes a
    /// range pointer, nil here).
    static func paragraphStyle(of string: NSAttributedString) -> NSParagraphStyle? {
        guard string.length > 0 else {
            return nil
        }
        return unsafe string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    }

    /// The runs of `string` with their font and foreground colour.
    static func attributeRuns(of string: NSAttributedString) -> [AttributeRun] {
        var runs: [AttributeRun] = []
        let whole = NSRange(location: 0, length: string.length)
        unsafe string.enumerateAttributes(in: whole) { attributes, range, _ in
            let coreText = attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)]
            runs.append(
                AttributeRun(
                    text: (string.string as NSString).substring(with: range), font: attributes[.font] as? NSFont,
                    colour: attributes[.foregroundColor] as? NSColor,
                    coreTextColour: coreText.flatMap { CFGetTypeID($0 as CFTypeRef) == CGColor.typeID ? ($0 as! CGColor) : nil },
                    colourFromContext: attributes[NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)] != nil))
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
    /// Its Core Text foreground colour, when it names one.
    let coreTextColour: CGColor?
    /// Whether Core Text draws it in the drawing context's fill colour instead of an attribute's.
    let colourFromContext: Bool
}
