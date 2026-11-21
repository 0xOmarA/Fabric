internal import AppKit
internal import FabricComponents
internal import FabricRichText

/// Markdown shortcuts applied to the storage after a committed insertion (ES 1.7.7): FabricRichText decides, the
/// composer edits. Each applied shortcut is one undo group, so one Undo restores the literal characters (I18N-06).
extension ComposerTextView {
    /// The longest block marker with its space (`999999999. `); only that much of a line is checked for one.
    private static let longestBlockMarker = 11
    /// How far back from the caret the inline rules may look, plus slack for a surrogate pair.
    private static let inlineWindow = 520

    /// Applies the block or inline shortcut the inserted text completes, if any.
    func applyShortcuts(after inserted: String) {
        guard case .enabled = shortcutSettings.formatAsYouType, let last = inserted.last, selectedRange().length == 0 else {
            return
        }
        if last == " " {
            applyBlockShortcut()
        }
        if "*_~`)".contains(last) {
            applyInlineShortcut()
        }
    }

    /// `- `, `* `, `1. `, `> ` or (with the setting) `#` to `###` at the start of a plain paragraph.
    private func applyBlockShortcut() {
        let caret = selectedRange().location
        let paragraph = paragraphRange(at: caret)
        let typedLength = caret - paragraph.location
        let current = self.paragraph(at: paragraph.location)
        guard Self.takesBlockShortcuts(current?.block), typedLength > 0, typedLength <= Self.longestBlockMarker else {
            return
        }
        let typed = (string as NSString).substring(with: NSRange(location: paragraph.location, length: typedLength))
        guard case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: typed, typed: " ", settings: shortcutSettings) else {
            return
        }
        let depth = shortcut.block.isListItem ? (current?.depth ?? 0) : 0
        asUndoGroup {
            replace(NSRange(location: paragraph.location + shortcut.marker.lowerBound, length: shortcut.marker.count), with: ComposerNativeEditor.emptyText())
            setSelectedRange(NSRange(location: paragraph.location, length: 0))
            setBlock(ComposerParagraph(shortcut.block, depth: depth), ofParagraphAt: paragraph.location)
            setSelectedRange(NSRange(location: caret - shortcut.marker.count, length: 0))
            syncTrailingTypingAttributes()
        }
    }

    /// Whether a paragraph of `block` turns into another block when its line starts with a marker: a plain one, and a
    /// list item or quote line, which the new-line key continues, so typing "- a", a new line and "- b" gives the list a
    /// Markdown typist reads. A code line keeps every character.
    private static func takesBlockShortcuts(_ block: ComposerBlock?) -> Bool {
        switch block {
        case .none, .bulletedItem, .numberedItem, .quote: true
        case .codeBlock, .heading: false
        }
    }

    /// `**x**`, `*x*`, `_x_`, `~~x~~`, `` `x` `` or `[text](url)` closed at the caret.
    private func applyInlineShortcut() {
        let caret = selectedRange().location
        let paragraph = paragraphRange(at: caret)
        let start = max(paragraph.location, caret - Self.inlineWindow)
        let end = min(paragraph.location + paragraph.length, caret + 1)
        let window = NSRange(location: start, length: end - start)
        let text = (string as NSString).substring(with: window)
        let result = MarkdownShortcuts.inlineShortcut(in: text, caret: caret - start, opaque: opaqueRanges(in: window), settings: shortcutSettings)
        guard case .format(let shortcut) = result else {
            return
        }
        let block = self.paragraph(at: paragraph.location)
        let absolute = { (range: Range<Int>) in NSRange(location: start + range.lowerBound, length: range.count) }
        let content = NSRange(location: start + shortcut.content.lowerBound - shortcut.opening.count, length: shortcut.content.count)
        asUndoGroup {
            replace(absolute(shortcut.closing), with: ComposerNativeEditor.emptyText())
            replace(absolute(shortcut.opening), with: ComposerNativeEditor.emptyText())
            reformat(content, block: block) { format in
                var formatted = format
                switch shortcut.format {
                case .style(let style): formatted.styles.insert(style)
                case .link(let url): formatted.link = url
                }
                return formatted
            }
            setSelectedRange(NSRange(location: content.location + content.length, length: 0))
            typingAttributes = typography.attributes(for: .plain, in: block)
        }
    }

    /// The window-relative ranges the inline rules must not touch: pills, code spans and links.
    private func opaqueRanges(in window: NSRange) -> [Range<Int>] {
        guard let storage else {
            return []
        }
        let ranges = ComposerRuns.runs(of: storage, in: window).compactMap { run -> Range<Int>? in
            let opaque: Bool =
                switch run.attachment {
                case .none: run.format.isOpaque
                case .pill, .emote, .other: true
                }
            return opaque ? (run.range.location - window.location)..<(run.range.location - window.location + run.range.length) : nil
        }
        return ranges
    }
}
