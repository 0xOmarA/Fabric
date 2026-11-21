package import AppKit

/// The native TextKit 2 editing surface shared by the inline and conversation composers.
package enum ComposerNativeEditor {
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

    /// Sets up native text editing without changing the host's input-method or spelling routes.
    package static func configure(_ view: NSTextView, typingAttributes: [NSAttributedString.Key: Any], applySpelling: () -> Void) {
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
