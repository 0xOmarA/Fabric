package import AppKit
package import FabricRichText
package import FabricProtocol
internal import FabricCore

/// The composer's own edits of its storage: each goes through `shouldChangeText`, `replaceCharacters` and
/// `didChangeText`, so the text system registers its undo, and each is its own undo group (ES 1.8.6 rule 3). An edit
/// the user asked for (paste, accepted suggestion) reports itself to the controller once it is done.
extension ComposerTextView {
    /// The text storage, reached through TextKit 2's content storage: `NSTextView.textStorage` is declared
    /// `unowned(unsafe)`, which strict memory safety refuses.
    package var storage: NSTextStorage? {
        textContentStorage?.textStorage
    }

    /// The document the composer shows.
    package var document: RichDocument {
        ComposerSerializer.document(from: attributedString())
    }

    /// Replaces the whole text with `document`, as one undoable edit, with the caret at the end. The controller
    /// calls it to load a draft, an edited message or a failed send, so the view does not report it back: a loaded
    /// draft must not announce typing, and the controller schedules whatever a load needs itself.
    package func setDocument(_ document: RichDocument) {
        let text = ComposerSerializer.attributedString(from: document, typography: typography)
        asUndoGroup {
            replace(NSRange(location: 0, length: (string as NSString).length), with: text)
        }
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
        typingAttributes = typography.plainAttributes
        loadEmoteImages()
    }

    /// Inserts the custom emote of `image` over `range` (an autocomplete query), followed by a space, as one undoable edit
    /// the controller hears of (DESIGN.md C57, C58): an attachment whose alt text is the image's body, else its
    /// shortcode, and whose title is the shortcode.
    package func insertEmote(_ image: ImagePackImage, replacing range: NSRange) {
        let block = paragraphBlock(at: range.location)
        let alt = image.body.flatMap { $0.isEmpty ? nil : $0 } ?? image.shortcode
        let emote = NSMutableAttributedString(attributedString: NSAttributedString(attachment: EmoteAttachment(source: image.url, alt: alt, title: image.shortcode)))
        emote.addAttributes(typography.attributes(for: .plain, in: block), range: NSRange(location: 0, length: emote.length))
        emote.append(NSAttributedString(string: " ", attributes: typography.attributes(for: .plain, in: block)))
        asUserEdit {
            replace(range, with: emote)
            setSelectedRange(NSRange(location: range.location + emote.length, length: 0))
        }
        loadEmoteImages()
    }

    /// Ends every emote image subscription of the field: its composer is let go (`ComposerController`'s deinit), and the
    /// field itself may outlive it.
    package func releaseEmoteImages() {
        if let images = emoteImages {
            emoteTokens.values.forEach(images.release)
        }
        emoteTokens = [:]
    }

    /// Asks `emoteImages` for the image of every emote in the text that has none yet, once per image; each image that
    /// arrives is drawn at once. The subscriptions last until the composer is let go (`releaseEmoteImages()`).
    package func loadEmoteImages() {
        guard let images = emoteImages, let storage else {
            return
        }
        for run in ComposerRuns.runs(of: storage) {
            guard case .emote(let emote) = run.attachment, EmoteImageCache.shared.image(for: emote.source) == nil, emoteTokens[emote.source] == nil else {
                continue
            }
            let source = emote.source
            let pixels = Int(ceil(FabricFont.font(.mentionOther).ascender - FabricFont.font(.mentionOther).descender) * 2)
            emoteTokens[source] = images.subscribe(emote.inlineImage, pixels: pixels) { [weak self] image in
                EmoteImageCache.shared.set(image, for: source)
                self?.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    /// The text Accessibility reads for `range`: AppKit's, with each custom emote carrying an image element named by
    /// its alt text as the run's attachment (`AXAttachment`), so VoiceOver reads the emote by its description instead of
    /// the bare object replacement character the text holds (DESIGN.md C57: its alt text is its VoiceOver label).
    override package func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let base = super.accessibilityAttributedString(for: range), let storage else {
            return super.accessibilityAttributedString(for: range)
        }
        let text = NSMutableAttributedString(attributedString: base)
        let key = NSAttributedString.Key("AXAttachment")
        for run in ComposerRuns.runs(of: storage, in: range) {
            guard case .emote(let emote) = run.attachment else {
                continue
            }
            let start = run.range.location - range.location
            let span = NSRange(location: max(start, 0), length: min(run.range.length, text.length - max(start, 0)))
            guard span.length > 0 else {
                continue
            }
            text.addAttribute(key, value: emoteElement(emote), range: span)
        }
        return text
    }

    /// The image element of `emote`, labelled with its alt text and parented to the field.
    private func emoteElement(_ emote: EmoteValue) -> NSAccessibilityElement {
        if let element = emoteElements[emote] {
            return element
        }
        let element = NSAccessibilityElement.element(withRole: .image, frame: .zero, label: emote.alt, parent: self) as? NSAccessibilityElement
            ?? NSAccessibilityElement()
        element.setAccessibilityRole(.image)
        element.setAccessibilityLabel(emote.alt)
        emoteElements[emote] = element
        return element
    }

    /// Empties the composer without an undo step: a sent message is gone from the composer, not undoable into it.
    package func clear() {
        editingAsComposer {
            storage?.setAttributedString(NSAttributedString())
            undoManager?.removeAllActions()
            typingAttributes = typography.plainAttributes
            didChangeText()
        }
    }

    /// Inserts `document` at the selection, as one undoable edit the controller hears of (pasted HTML, RTF or
    /// Markdown).
    package func insert(_ document: RichDocument) {
        let text = ComposerSerializer.attributedString(from: document, typography: typography)
        let range = selectedRange()
        asUserEdit {
            replace(range, with: text)
            setSelectedRange(NSRange(location: range.location + text.length, length: 0))
        }
    }

    /// Inserts a pill for `target` over `range` (an autocomplete query), followed by a space, as one undoable edit
    /// the controller hears of.
    package func insertPill(_ target: MentionTarget, displayText: String, replacing range: NSRange) {
        let block = paragraphBlock(at: range.location)
        let pill = NSMutableAttributedString(attributedString: NSAttributedString(attachment: PillAttachment(target: target, displayText: displayText)))
        pill.addAttributes(typography.attributes(for: .plain, in: block), range: NSRange(location: 0, length: pill.length))
        pill.append(NSAttributedString(string: " ", attributes: typography.attributes(for: .plain, in: block)))
        asUserEdit {
            replace(range, with: pill)
            setSelectedRange(NSRange(location: range.location + pill.length, length: 0))
        }
    }

    /// Replaces `range` with plain `text` in the paragraph's block, as one undoable edit the controller hears of
    /// (pasted text, an accepted emoji or command).
    package func replace(_ range: NSRange, withPlain text: String) {
        let inserted = NSAttributedString(string: text, attributes: typography.attributes(for: .plain, in: paragraphBlock(at: range.location)))
        asUserEdit {
            replace(range, with: inserted)
            setSelectedRange(NSRange(location: range.location + inserted.length, length: 0))
        }
    }

    /// Runs `body`, an edit the user asked the composer for, as one undo group whose sub-edits trigger nothing, then
    /// tells the controller once, so the draft save, autocomplete and composing signals follow it as they follow a
    /// keystroke (ES 1.8.6 rules 8 and 11). Markdown shortcuts use `asUndoGroup` alone: they run inside the reaction
    /// to the keystroke that completed them, which tells the controller itself.
    func asUserEdit(_ body: () -> Void) {
        asUndoGroup {
            editingAsComposer(body)
        }
        reportComposerEdit()
    }

    /// Runs `body` with the composer as the storage's editor, so `didChangeText` reacts to none of its changes;
    /// the previous editor comes back afterwards, so nested composer edits keep the outer one silent to its end.
    func editingAsComposer(_ body: () -> Void) {
        let previous = editSource
        editSource = .composer
        defer { editSource = previous }
        body()
    }

    /// Runs `body` as one undo group of its own, separate from the typing before it, so one Undo reverts exactly it
    /// (I18N-06). The text system's typing undo is one coalesced action registered when typing starts, so a later
    /// keystroke's event has no open group and the shortcut's group is a step of its own. When a shortcut completes
    /// on the very first keystroke after a coalescing break, that keystroke's event group is already open and the
    /// shortcut joins it: Undo then removes the keystroke with the shortcut. Closing the event's group early is not an
    /// option: an explicitly reopened group stays as an empty undo step, and leaving it closed makes the run loop's
    /// own closing unbalanced.
    func asUndoGroup(_ body: () -> Void) {
        breakUndoCoalescing()
        guard let undo = undoManager else {
            body()
            return
        }
        undo.beginUndoGrouping()
        body()
        breakUndoCoalescing()
        undo.endUndoGrouping()
    }

    /// Replaces `range` with `text` and registers its undo itself, so it lands in the enclosing undo group: the text
    /// system's own registration coalesces edits and registers them late, which would split one shortcut into two
    /// undo steps. Delegates and text checking still hear of the change through `shouldChangeText`; nothing of the
    /// composer reacts to it. Its undo (and redo) is a change the user asked for, so it tells the controller when it
    /// is not nested in a composer edit; an undo step of several parts tells it once per part, the last with the
    /// final text.
    func replace(_ range: NSRange, with text: NSAttributedString) {
        guard let storage else {
            return
        }
        let undoing = allowsUndo
        allowsUndo = false
        let allowed = shouldChangeText(in: range, replacementString: text.string)
        allowsUndo = undoing
        guard allowed else {
            return
        }
        let previous = storage.attributedSubstring(from: range)
        editingAsComposer {
            storage.replaceCharacters(in: range, with: text)
            let inserted = NSRange(location: range.location, length: text.length)
            undoManager?.registerUndo(withTarget: self) { view in
                view.replace(inserted, with: previous)
                view.setSelectedRange(NSRange(location: inserted.location + previous.length, length: 0))
                view.reportComposerEdit()
            }
            didChangeText()
        }
    }

    /// Sets the attributes of `range` from `transform` of each run's format, as a replacement of the range by the
    /// same characters: the text system registers a replacement's undo at once, so it lands in the enclosing undo
    /// group, where an attribute-only change would be registered later and fall into the next one.
    func reformat(_ range: NSRange, block: ComposerBlock?, _ transform: (InlineFormat) -> InlineFormat) {
        guard let storage, range.length > 0 else {
            return
        }
        replace(range, with: reformatted(storage.attributedSubstring(from: range), block: block, transform))
    }

    /// `text` with each text run's attributes set from `transform` of its format; pills keep theirs.
    func reformatted(_ text: NSAttributedString, block: ComposerBlock?, _ transform: (InlineFormat) -> InlineFormat) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        for run in ComposerRuns.runs(of: text) {
            if case .none = run.attachment {
                copy.setAttributes(typography.attributes(for: transform(run.format), in: block), range: run.range)
            } else {
                copy.addAttributes(typography.attributes(for: .plain, in: block), range: run.range)
            }
        }
        return copy
    }

    /// The range of the paragraph holding `location`, without its terminating separator.
    func paragraphRange(at location: Int) -> NSRange {
        let text = string as NSString
        let full = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        var length = full.length
        while length > 0, ComposerLineReader.isLineSeparator(text.character(at: full.location + length - 1)) {
            length -= 1
        }
        return NSRange(location: full.location, length: length)
    }

    /// The block of the paragraph holding `location`.
    func paragraphBlock(at location: Int) -> ComposerBlock? {
        let paragraph = paragraphRange(at: location)
        let text = string as NSString
        let probe = paragraph.length > 0 ? paragraph.location : min(paragraph.location, text.length - 1)
        guard probe >= 0, probe < text.length, let storage else {
            return (typingAttributes[.composerBlock] as? ComposerBlockMarker)?.block
        }
        return ComposerRuns.block(of: storage, at: probe)
    }

    /// Gives the paragraph holding `location` a block (or none), keeping each run's inline format.
    func setBlock(_ block: ComposerBlock?, ofParagraphAt location: Int) {
        let paragraph = paragraphRange(at: location)
        let text = string as NSString
        let withSeparator = NSRange(location: paragraph.location, length: min(paragraph.length + 1, text.length - paragraph.location))
        reformat(withSeparator, block: block) { $0 }
        typingAttributes = typography.attributes(for: InlineFormat(attributes: typingAttributes), in: block)
    }

    /// The caret's rectangle in the view's coordinates, from TextKit 2's selection segments; `nil` before layout.
    package func caretRect() -> NSRect? {
        statistics.layoutPasses &+= 1
        guard let layout = textLayoutManager, let content = textContentStorage,
            let location = content.location(content.documentRange.location, offsetBy: selectedRange().location),
            let range = NSTextRange(location: location, end: location)
        else {
            return nil
        }
        var caret: NSRect?
        layout.enumerateTextSegments(in: range, type: .selection, options: []) { _, frame, _, _ in
            caret = frame
            return false
        }
        let origin = textContainerOrigin
        return caret.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
    }

    /// The height the text takes laid out `width` wide by the view's own TextKit 2 layout manager, the empty line after a
    /// final line break included, so lists, quotes and code blocks measure as they draw. The view takes `width` first, as
    /// its next layout gives it, so a box sized during a live resize measures at its new width.
    package func laidOutHeight(width: CGFloat) -> CGFloat {
        if abs(frame.width - width) > 0.25 {
            frame.size.width = width
        }
        guard let layout = textLayoutManager else {
            return 0
        }
        var bottom: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let top = fragment.layoutFragmentFrame.minY
            for line in fragment.textLineFragments {
                bottom = max(bottom, top + line.typographicBounds.maxY)
            }
            bottom = max(bottom, fragment.layoutFragmentFrame.maxY)
            return true
        }
        return bottom
    }

    /// What the caret's line is, for the Return rules.
    func caretLine() -> CaretLine {
        let paragraph = paragraphRange(at: selectedRange().location)
        let line = (string as NSString).substring(with: paragraph)
        switch paragraphBlock(at: paragraph.location) {
        case .codeBlock: return line == "```" ? .insideCodeBlock(.closingFence) : .insideCodeBlock(.code)
        case .bulletedItem, .numberedItem, .quote, .heading: return .ordinary
        case .none:
            guard case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: line, typed: "\n", settings: shortcutSettings),
                case .codeBlock(let language) = shortcut.block
            else {
                return .ordinary
            }
            return .codeFence(language)
        }
    }

    /// Inserts a newline. Inside a code block the new line stays code; any other new line starts plain, so a list
    /// item or quote line takes its marker as the shortcut typist reads it (ES 1.7.7).
    func insertComposerNewline() {
        let block = paragraphBlock(at: selectedRange().location)
        super.insertNewline(nil)
        if case .codeBlock = block {
            return
        }
        if block != nil {
            setBlock(nil, ofParagraphAt: selectedRange().location)
        }
    }

    /// Return on a fence line: the line becomes an empty code block in `language`, an edit the controller hears of.
    func openCodeBlock(_ language: CodeLanguage) {
        let paragraph = paragraphRange(at: selectedRange().location)
        asUserEdit {
            replace(paragraph, with: NSAttributedString(string: "", attributes: typography.attributes(for: .plain, in: .codeBlock(language))))
            setSelectedRange(NSRange(location: paragraph.location, length: 0))
            setBlock(.codeBlock(language), ofParagraphAt: paragraph.location)
        }
    }

    /// Return on a closing fence: the fence goes and the line continues as plain text, an edit the controller hears
    /// of.
    func closeCodeBlock() {
        let paragraph = paragraphRange(at: selectedRange().location)
        asUserEdit {
            replace(paragraph, with: NSAttributedString(string: "", attributes: typography.plainAttributes))
            setSelectedRange(NSRange(location: paragraph.location, length: 0))
            setBlock(nil, ofParagraphAt: paragraph.location)
        }
    }
}
