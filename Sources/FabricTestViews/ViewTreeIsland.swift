package import AppKit

/// AppKit imports a view's window and superview as `unowned(unsafe)`. Read them on the
/// main actor while the test holds the window and views. Bitmap contexts own their memory,
/// the unmanaged result of `perform(_:with:)` is discarded unread, range pointers are nil,
/// and attribute enumeration never writes through the stop pointer.
@MainActor
package enum ViewTreeIsland {
    /// Turns on the application's enhanced user interface, the attribute VoiceOver sets, so hosted SwiftUI builds its
    /// accessibility elements: AppKit answers the message but declares no Swift API for it.
    package static func enableEnhancedUserInterface() {
        _ = unsafe NSApplication.shared.perform(NSSelectorFromString("accessibilitySetEnhancedUserInterfaceAttribute:"), with: NSNumber(value: true))
    }

    /// The window `view` is in (`NSView.window` is imported as `unowned(unsafe)`).
    package static func window(of view: NSView) -> NSWindow? {
        unsafe view.window
    }

    /// Where `text` lays out the first line of the characters in `range`, in screen coordinates, as it tells an input
    /// method (`firstRect(forCharacterRange:actualRange:)` takes a range pointer, nil here); empty when it laid out none.
    package static func firstLineRect(of text: NSTextView, range: NSRange) -> NSRect {
        unsafe text.firstRect(forCharacterRange: range, actualRange: nil)
    }

    /// An sRGB bitmap context `width` by `height` pixels that owns its memory: `CGContext`'s initializer takes a data
    /// pointer, here nil.
    nonisolated package static func bitmapContext(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        return unsafe CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The paragraph style of `string`'s first character, when it names one (`attribute(_:at:effectiveRange:)` takes a
    /// range pointer, nil here).
    package static func paragraphStyle(of string: NSAttributedString) -> NSParagraphStyle? {
        guard string.length > 0 else {
            return nil
        }
        return unsafe string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    }

    /// A hosted view may outlive its card. The test keeps both alive while checking detachment.
    package static func isDetached(_ view: NSView) -> Bool {
        unsafe view.superview == nil
    }
}

/// Direct reads of rendered AppKit text for UI and design tests.
extension NSAttributedString {
    /// Reads AppKit's original runs on the main actor, including attachments and application attributes.
    @MainActor package var displayRuns: [DisplayRun] {
        var result: [DisplayRun] = []
        let text = string as NSString
        unsafe enumerateAttributes(in: NSRange(location: 0, length: length)) { attributes, range, _ in
            result.append(DisplayRun(text: text.substring(with: range), attributes: attributes))
        }
        return result
    }
}

/// One text span and its AppKit attributes. Native fonts and attachments stay on the main actor.
@MainActor
package struct DisplayRun {
    /// The substring covered by these attributes.
    package let text: String
    /// The original attributes, including custom message keys.
    package let attributes: [NSAttributedString.Key: Any]

    /// Typeface on this span.
    package var font: NSFont? { attributes[.font] as? NSFont }
    /// Foreground colour, if set.
    package var colour: NSColor? { attributes[.foregroundColor] as? NSColor }
    /// The attached file or inline drawing.
    package var attachment: NSTextAttachment? { attributes[.attachment] as? NSTextAttachment }
}
