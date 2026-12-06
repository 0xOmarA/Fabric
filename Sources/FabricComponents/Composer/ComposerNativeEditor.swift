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

    /// Whether a UTF-16 unit ends a line.
    static func isLineBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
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
        // The editor view paints the selection along each line's text itself, as Slack's does.
        view.selectedTextAttributes = [.backgroundColor: NSColor.clear]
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

    /// Paints the marks and the selection in the dirty area before letting TextKit draw the text and caret.
    override public func draw(_ dirtyRect: NSRect) {
        documentDecoration?()?.draw(in: dirtyRect)
        drawSelection(in: dirtyRect)
        super.draw(dirtyRect)
    }

    /// The selection is painted here, so any change of it repaints the editor.
    override open func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }

    /// The window's key state changes the selection's colour.
    override open func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    /// TextKit's own selection layer paints whole lines whatever `selectedTextAttributes` say, so it stays hidden.
    override open func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        Self.hideSystemSelection(subview)
    }

    /// AppKit may show its selection layer again while it lays out.
    override open func layout() {
        super.layout()
        subviews.forEach(Self.hideSystemSelection)
    }

    /// Hides `view` when it is TextKit's selection layer.
    private static func hideSystemSelection(_ view: NSView) {
        if !view.isHidden, NSStringFromClass(type(of: view)) == "_NSTextSelectionView" {
            view.isHidden = true
        }
    }

    /// Slack's web view lays the system's selection colour over the field at this opacity.
    package static let selectionOpacity: CGFloat = 0.8

    /// The selection as Slack paints it: across each line's selected text only, with a space's width more where the
    /// selection carries on past the line's end, so an empty selected line shows a narrow bridge.
    private func drawSelection(in dirtyRect: NSRect) {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { return }
        let rects = Self.selectionRects(of: self, ranges: ranges)
        guard !rects.isEmpty else { return }
        let emphasized = unsafe window?.isKeyWindow == true && window?.firstResponder === self
        (emphasized ? NSColor.selectedTextBackgroundColor.withAlphaComponent(Self.selectionOpacity) : NSColor.unemphasizedSelectedTextBackgroundColor).setFill()
        for rect in rects where rect.intersects(dirtyRect) {
            rect.fill(using: .sourceOver)
        }
    }

    /// The rectangles of `ranges` in `view`, one per laid out line they touch.
    static func selectionRects(of view: NSTextView, ranges: [NSRange]) -> [CGRect] {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager as? NSTextContentStorage else {
            return []
        }
        let text = view.string as NSString
        let origin = view.textContainerOrigin
        let bridge = ((view.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: NSFont.systemFontSize))
            .advancement(forGlyph: NSGlyph(32)).width
        let width = max(bridge, 3)
        var rects: [CGRect] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let frame = fragment.layoutFragmentFrame
            let lines = fragment.textLineFragments
            for (index, line) in lines.enumerated() {
                let lineStart = start + line.characterRange.location
                var lineEnd = lineStart + line.characterRange.length
                var breaks = 0
                while lineEnd - breaks > lineStart, lineEnd - breaks <= text.length,
                      ComposerNativeEditor.isLineBreak(text.character(at: lineEnd - breaks - 1)) {
                    breaks += 1
                }
                let textEnd = lineEnd - breaks
                if breaks == 0, index + 1 == lines.count, lineEnd < text.length,
                   ComposerNativeEditor.isLineBreak(text.character(at: lineEnd)) {
                    lineEnd += 1
                }
                let top = frame.minY + line.typographicBounds.minY
                let bottom = index + 1 < lines.count ? frame.minY + lines[index + 1].typographicBounds.minY : frame.maxY
                for range in ranges {
                    let from = max(range.location, lineStart)
                    let to = min(range.location + range.length, textEnd)
                    let crossesEnd = range.location <= textEnd && range.location + range.length > textEnd && lineEnd > textEnd
                    guard from < to || crossesEnd else { continue }
                    let x0 = from < to ? line.locationForCharacter(at: from - start).x : line.locationForCharacter(at: textEnd - start).x
                    var x1 = from < to ? line.locationForCharacter(at: to - start).x : x0
                    if crossesEnd { x1 += width }
                    rects.append(CGRect(x: frame.minX + x0 + origin.x, y: top + origin.y, width: max(0, x1 - x0), height: max(0, bottom - top)))
                }
            }
            return true
        }
        return rects
    }
}
