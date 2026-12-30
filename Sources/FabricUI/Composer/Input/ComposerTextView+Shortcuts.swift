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
        guard case .enabled = shortcutSettings.formatAsYouType, let last = inserted.last, selectedRange().length == 0 else { return }
        guard inserted.count == 1 else {
            // A whole message inserted in one operation can contain Slack markup.
            // Show the conversion immediately and give Undo the literal original.
            guard inserted == string, inserted.contains(where: { "*_~`:>".contains($0) }),
                  paragraph(at: 0) == nil, InlineFormat(attributes: typingAttributes) == .plain else { return }
            let original = document
            let formatted = withSlackMarkup(original)
            guard formatted != original else { return }
            asUndoGroup {
                let text = ComposerSerializer.attributedString(from: formatted, typography: typography)
                replace(NSRange(location: 0, length: string.utf16.count), with: text)
                setSelectedRange(NSRange(location: text.length, length: 0))
            }
            return
        }
        if case .codeBlock = paragraph(at: selectedRange().location)?.block { return }
        if " `>".contains(last), applyBlockShortcut(typed: last) {
            return
        }
        if "*_~`)>".contains(last) {
            applyInlineShortcut()
        }
        switch last {
        case ":": applyEmojiShortcode()
        case "\"", "'": curlQuote(last)
        case " ": linkTypedAddress()
        default: break
        }
    }

    /// Whether the character at `location` is in code: a code block's line, an inline code run, or after an open
    /// backtick on its line, where Slack's box leaves every character as typed.
    func isInCode(at location: Int) -> Bool {
        if case .codeBlock = paragraph(at: location)?.block {
            return true
        }
        guard let storage, location >= 0, location < storage.length else {
            return false
        }
        if ComposerRuns.runs(of: storage, in: NSRange(location: location, length: 1)).first?.format.styles.contains(.code) == true {
            return true
        }
        let line = paragraphRange(at: location)
        let before = (string as NSString).substring(with: NSRange(location: line.location, length: location - line.location))
        return before.filter { $0 == "`" }.count % 2 == 1
    }

    /// `:name:` closed at the caret becomes its emoji, as Slack's box turns it, in one undo group.
    private func applyEmojiShortcode() {
        let caret = selectedRange().location
        let line = paragraphRange(at: caret)
        let start = max(line.location, caret - ComposerTypingRules.longestShortcode)
        let text = (string as NSString).substring(with: NSRange(location: start, length: caret - start))
        guard let (range, name) = ComposerTypingRules.shortcode(endingIn: text), let entry = EmojiTable.entry(named: name),
            !isInCode(at: caret - 1)
        else {
            return
        }
        let replaced = NSRange(location: start + range.lowerBound, length: range.count)
        let emoji = NSAttributedString(string: entry.emoji, attributes: typingAttributes)
        asUndoGroup {
            replace(replaced, with: emoji)
            setSelectedRange(NSRange(location: replaced.location + emoji.length, length: 0))
        }
    }

    /// A straight quote just typed becomes a curly one outside code, as in Slack's box; Undo gives the straight one back.
    private func curlQuote(_ typed: Character) {
        let caret = selectedRange().location
        guard caret > 0, !isInCode(at: caret - 1), let storage else {
            return
        }
        let line = paragraphRange(at: caret - 1)
        let previous: Character? =
            caret - 1 > line.location ? (string as NSString).substring(with: NSRange(location: caret - 2, length: 1)).first : nil
        let curly = ComposerTypingRules.curlyQuote(typed, after: previous)
        guard curly != String(typed) else {
            return
        }
        let quote = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: caret - 1, length: 1)))
        quote.replaceCharacters(in: NSRange(location: 0, length: 1), with: curly)
        asUndoGroup {
            replace(NSRange(location: caret - 1, length: 1), with: quote)
            setSelectedRange(NSRange(location: caret, length: 0))
        }
    }

    /// A link inferred from a typed word always points to its current spelling. AppKit edits the
    /// characters on Undo and Redo too. Adjusting attributes here keeps that one native edit intact.
    func refreshTypedAddresses(after edit: NSRange) {
        guard let storage, edit.location <= storage.length, edit.length <= storage.length - edit.location else { return }
        let start = max(edit.location - 1, 0)
        let end = min(NSMaxRange(edit) + 1, storage.length)
        let affected = NSRange(location: start, length: end - start)
        guard !ComposerRuns.typedAddresses(in: storage, range: affected).isEmpty else { return }
        let line = (storage.string as NSString).paragraphRange(for: affected)
        for range in ComposerRuns.typedAddresses(in: storage, range: line) where NSIntersectionRange(affected, range).length > 0 {
            let text = (storage.string as NSString).substring(with: range)
            storage.beginEditing()
            storage.removeAttribute(.link, range: range)
            for word in text.split(whereSeparator: \.isWhitespace) {
                guard let (span, link) = ComposerTypingRules.typedAddress(endingIn: String(word)), let url = URL(string: link.rawValue) else { continue }
                let start = range.location + word.startIndex.utf16Offset(in: text) + span.lowerBound
                storage.addAttribute(.link, value: url, range: NSRange(location: start, length: span.count))
            }
            storage.endEditing()
        }
    }

    /// A web or mail address just ended by a typed space becomes a link, as Slack's box links it; the space stays plain.
    private func linkTypedAddress() {
        let caret = selectedRange().location
        let end = caret - 1
        let line = paragraphRange(at: end)
        let text = string as NSString
        var start = end
        while start > line.location, end - start < 2_048,
            let scalar = Unicode.Scalar(text.character(at: start - 1)), !CharacterSet.whitespacesAndNewlines.contains(scalar)
        {
            start -= 1
        }
        guard start < end, let storage else {
            return
        }
        let word = text.substring(with: NSRange(location: start, length: end - start))
        guard let (range, url) = ComposerTypingRules.typedAddress(endingIn: word) else {
            return
        }
        let linked = NSRange(location: start + range.lowerBound, length: range.count)
        let touched = ComposerRuns.runs(of: storage, in: linked).contains { run in
            if case .none = run.attachment { run.format.isOpaque } else { true }
        }
        guard !touched, !isInCode(at: linked.location) else {
            return
        }
        let block = paragraph(at: linked.location)
        asUndoGroup {
            reformat(linked, block: block) { format in
                var formatted = format
                formatted.link = url
                formatted.followsAddress = true
                return formatted
            }
            setSelectedRange(NSRange(location: caret, length: 0))
        }
    }

    /// `- `, `* `, `1. ` or one to six hashes followed by a space at a paragraph start, and Slack's `>` and
    /// triple backtick, which start a quote or a code block as soon as they are typed there; whether one applied.
    private func applyBlockShortcut(typed character: Character) -> Bool {
        let caret = selectedRange().location
        let paragraph = paragraphRange(at: caret)
        let typedLength = caret - paragraph.location
        let current = self.paragraph(at: paragraph.location)
        let instant = character != " "
        // A fence opens code on a quote's line, which keeps it in the quote, and on a list item, which leaves the list.
        let fenceOnBlock = character == "`" && (current?.block == .quote || current?.block.isListItem == true)
        let quoteOnEmptyContinuation = character == ">" && current?.block == .quote && current?.keepsEmptyQuoteLine == false && paragraph.length == typedLength
        let takes = instant ? current == nil || fenceOnBlock || quoteOnEmptyContinuation : Self.takesBlockShortcuts(current?.block)
        guard takes, typedLength > 0, typedLength <= Self.longestBlockMarker else {
            return false
        }
        let typed = (string as NSString).substring(with: NSRange(location: paragraph.location, length: typedLength))
        guard case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: typed, typed: character, settings: shortcutSettings),
              opaqueRanges(in: NSRange(location: paragraph.location, length: typedLength)).isEmpty else {
            return false
        }
        // “22. Can you bring them?” is an answer. Start a list on “1. ”
        // or use the writer's chosen number inside an explicit list.
        if case .numberedItem = shortcut.block, typed != "1. ", current?.block.isListItem != true { return false }
        let depth = shortcut.block.isListItem && current?.block.isListItem == true ? (current?.depth ?? 0) : 0
        let leavesQuote = current?.block.isListItem == true && !shortcut.block.isListItem
        let block: ComposerParagraph
        if shortcut.block == .quote {
            block = ComposerParagraph(.quote, depth: current?.depth ?? 0, keepsEmptyQuoteLine: true)
        } else {
            block = leavesQuote ? ComposerParagraph(shortcut.block) : current?.becoming(shortcut.block, depth: depth) ?? ComposerParagraph(shortcut.block, depth: depth)
        }
        asUndoGroup {
            replace(NSRange(location: paragraph.location + shortcut.marker.lowerBound, length: shortcut.marker.count), with: ComposerNativeEditor.emptyText())
            setSelectedRange(NSRange(location: paragraph.location, length: 0))
            setBlock(block, ofParagraphAt: paragraph.location)
            setSelectedRange(NSRange(location: caret - shortcut.marker.count, length: 0))
            syncTrailingTypingAttributes()
        }
        // The quote is visible immediately on “>”. Allow the Markdown separator once.
        if shortcut.block == .quote { pendingQuoteSpace = selectedRange().location }
        return true
    }

    /// Whether a paragraph of `block` turns into another block when its line starts with a marker: a plain one, and a
    /// list item or quote line, which the new-line key continues, so typing "- a", a new line and "- b" gives the list a
    /// Markdown typist reads. A code line keeps every character.
    private static func takesBlockShortcuts(_ block: ComposerBlock?) -> Bool {
        switch block {
        case .none, .bulletedItem, .numberedItem, .quote: true
        case .codeBlock, .heading, .divider: false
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
                case .boldItalic: formatted.styles.formUnion([.bold, .italic])
                case .link(let url): formatted.link = url
                }
                return formatted
            }
            setSelectedRange(NSRange(location: content.location + content.length, length: 0))
            typingAttributes = typography.attributes(for: .plain, in: block)
        }
    }

    /// The window-relative ranges the inline rules must not touch: pills, code spans and links.
    func opaqueRanges(in window: NSRange) -> [Range<Int>] {
        guard let storage else {
            return []
        }
        let ranges = ComposerRuns.runs(of: storage, in: window).compactMap { run -> Range<Int>? in
            let opaque: Bool =
                switch run.attachment {
                case .none: run.format.isOpaque
                case .pill, .emote, .linkChip, .other: true
                }
            return opaque ? (run.range.location - window.location)..<(run.range.location - window.location + run.range.length) : nil
        }
        return ranges
    }
}

extension ComposerTextView {
    /// Apply markup only to new input. Sending and editing must respect literal characters left by Undo.
    func withSlackMarkup(_ document: RichDocument) -> RichDocument {
        guard case .enabled = shortcutSettings.formatAsYouType else {
            return document
        }
        return SlackMarkup.converted(document) { EmojiTable.entry(named: $0)?.emoji }
    }
}
