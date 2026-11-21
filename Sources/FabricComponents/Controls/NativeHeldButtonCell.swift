internal import AppKit

/// Reports AppKit tracking before a native button dispatches its action.
final class NativeHeldButtonCell: NSButtonCell {
    /// Receives changes during mouse tracking and cancellation.
    var heldDidChange: ((Bool) -> Void)?
    /// An optional replacement for the existing value's image while held.
    var heldImage: NSImage?

    /// Native tracking can paint the cell directly without going through its highlighted setter.
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        heldDidChange?(flag)
        super.highlight(flag, withFrame: cellFrame, in: controlView)
    }

    /// AppKit can also set the highlight while tracking or for a keyboard press.
    override var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                heldDidChange?(isHighlighted)
            }
        }
    }

    /// Reuses the native image frame, clipping and disabled treatment.
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
        super.drawImage(heldImage ?? image, withFrame: frame, in: controlView)
    }
}
