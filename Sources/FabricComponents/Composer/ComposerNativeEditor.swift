public import AppKit

/// The native TextKit 2 editing surface shared by the inline and conversation composers.
package enum ComposerNativeEditor {
    /// AppKit centres its insertion indicator on the text boundary, including at the start of an empty line.
    package static let caretInset: CGFloat = 2

    /// The scroll view includes room for the caret on either edge of the host's text column.
    package static func viewport(for textFrame: CGRect) -> CGRect {
        textFrame.insetBy(dx: -caretInset, dy: 0)
    }

    /// The editor's dimensions before its host lays out the live field.
    private static let initialSize = CGSize(width: 400, height: 60)

    /// Keeps storage, native input, undo and scroll geometry on one TextKit 2 stack.
    package static func textSystem() -> (frame: CGRect, container: NSTextContainer, storage: NSTextContentStorage) {
        let container = NSTextContainer(size: CGSize(width: initialSize.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let layout = NSTextLayoutManager()
        layout.textContainer = container
        let storage = NSTextContentStorage()
        storage.addTextLayoutManager(layout)
        return (CGRect(origin: .zero, size: initialSize), container, storage)
    }

    /// The native content shared by clearing the editor and deleting a literal shortcut.
    package static func emptyText() -> NSAttributedString { NSAttributedString() }

    /// The unformatted prefix AppKit exposes for accessibility list items.
    package static func accessibilityListPrefix(_ marker: String) -> NSAttributedString {
        NSAttributedString(string: marker + " ")
    }

    /// Sets up native text editing without changing the host's input-method or spelling routes.
    package static func configure(_ view: NSTextView, typingAttributes: [NSAttributedString.Key: Any], applySpelling: () -> Void) {
        view.textContainerInset = CGSize(width: caretInset, height: 0)
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.isEditable = true
        view.isSelectable = true
        applySpelling()
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.writingToolsBehavior = .complete
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.typingAttributes = typingAttributes
        view.setAccessibilityIdentifier("composer")
    }
}

/// The native editor draws its document marks behind TextKit's content.
open class ComposerNativeEditorView: NSTextView {
    /// Supplies the current marks and resolved palette from the editing document.
    package var documentDecoration: (() -> ComposerDocumentDecoration?)?

    /// Paints the marks in the dirty area before letting TextKit draw the text and caret.
    override public func draw(_ dirtyRect: NSRect) {
        documentDecoration?()?.draw(in: dirtyRect)
        super.draw(dirtyRect)
    }
}
