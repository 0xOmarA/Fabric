public import AppKit

/// AppKit views assembled in code have no archive representation. Declaring that once
/// also covers subclasses that need their own designated initializers.
open class ProgrammaticView: NSView {
    /// The initial frame, in the superview's coordinates.
    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    /// Fail before initializing any part of the object. A failing designated initializer
    /// in the base class would destroy subclass fields that were never initialized.
    @available(*, unavailable)
    public required convenience init?(coder: NSCoder) { nil }
}

/// A programmatic view whose layout and drawing start in the upper left.
open class FlippedProgrammaticView: ProgrammaticView {
    /// Positive y points down.
    override open var isFlipped: Bool { true }
}

/// A controller that constructs its view without loading a nib or storyboard.
open class ProgrammaticViewController: NSViewController {
    /// The subclass supplies the view.
    public init() {
        super.init(nibName: nil, bundle: nil)
    }

    /// As in ProgrammaticView, reject the archive before initializing any subclass fields.
    @available(*, unavailable)
    public required convenience init?(coder: NSCoder) { nil }
}
