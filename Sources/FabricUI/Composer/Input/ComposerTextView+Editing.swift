package import AppKit
package import FabricRichText
package import FabricProtocol
package import FabricCore
internal import FabricComponents

/// The composer's own edits of its storage: each goes through `shouldChangeText`, `replaceCharacters` and
/// `didChangeText`, so the text system registers its undo, and each is its own undo group (ES 1.8.6 rule 3). An edit
/// the user asked for (paste, accepted suggestion) reports itself to the controller once it is done.
extension ComposerTextView {
    /// The text storage, reached through TextKit 2's content storage: `NSTextView.textStorage` is declared
    /// `unowned(unsafe)`, which strict memory safety refuses.
    package var storage: NSTextStorage? {
        textContentStorage?.textStorage
    }

    var draftEditingPosition: DraftEditingPosition? {
        if let pendingDraftPosition { return pendingDraftPosition }
        guard let clip = enclosingScrollView?.contentView, clip.bounds.height > 0, !string.isEmpty else { return nil }
        let top = convert(clip.bounds, from: clip).minY
        let first = characterIndexForInsertion(at: CGPoint(x: textContainerInset.width, y: top + 1))
        let offset = top - (caretRect(at: first)?.minY ?? top)
        return writingPosition(first: first, offset: offset)
    }

    /// Moving between recipient editors can happen before either has a scroll view.
    var draftCopyPosition: DraftEditingPosition? {
        string.isEmpty ? nil : writingPosition(first: 0, offset: 0)
    }

    private func writingPosition(first: Int, offset: CGFloat) -> DraftEditingPosition {
        let leading = string.utf8.prefix { $0 == 10 }.count
        var position = DraftEditingPosition(
            selection: selectedRange(), firstCharacter: first, lineOffset: offset,
            leading: leading, trailing: string.utf8.reversed().prefix { $0 == 10 }.count,
            lastParagraph: trailingParagraph)
        if let storage {
            let body = NSRange(location: leading, length: storage.length - leading)
            position.typedAddresses = Set(ComposerRuns.typedAddresses(in: storage, range: body).map { $0.location - leading })
        }
        return position
    }

    func restoreEditingPosition(_ position: DraftEditingPosition) {
        let leading = position.leading - string.utf8.prefix { $0 == 10 }.count
        let trailing = position.trailing - string.utf8.reversed().prefix { $0 == 10 }.count
        if leading > 0 || trailing > 0 || position.lastParagraph != nil {
            asUndoGroup {
                if leading > 0 {
                    replace(NSRange(location: 0, length: 0), with: typography.text(String(repeating: "\n", count: leading)))
                }
                if trailing > 0 {
                    let end = string.utf16.count
                    // The first separator belongs to the preceding line, even when
                    // the writer has already left that block to start a plain line.
                    let previous = paragraph(at: end)
                    replace(NSRange(location: end, length: 0), with: typography.text("\n", in: previous))
                    if trailing > 1 {
                        replace(NSRange(location: end + 1, length: 0), with: typography.text(String(repeating: "\n", count: trailing - 1)))
                    }
                }
                if hasTrailingLine { setTrailingParagraph(position.lastParagraph) }
            }
        }
        let count = string.utf16.count
        guard position.selection.location <= count, position.selection.length <= count - position.selection.location,
              position.firstCharacter <= count else { return }
        setSelectedRange(position.selection)
        pendingDraftPosition = position
    }

    /// The surface now knows its real width and document height.
    func restoreDraftViewportIfNeeded() {
        guard let saved = pendingDraftPosition, let scroll = enclosingScrollView,
              scroll.contentView.bounds.height > 0, let line = caretRect(at: saved.firstCharacter) else { return }
        var target = scroll.contentView.bounds
        target.origin.y = scroll.contentView.convert(line, from: self).minY + saved.lineOffset
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        caretToReveal = false
        revealAfterRewrap = false
        pendingDraftPosition = nil
    }

    package var document: RichDocument {
        ComposerSerializer.document(from: attributedString())
    }

    /// Replaces the whole text with `document`, as one undoable edit, with the caret at the end. The controller
    /// calls it to load a draft, an edited message or a failed send, so the view does not report it back: a loaded
    /// draft must not announce typing, and the controller schedules whatever a load needs itself.
    package func setDocument(_ document: RichDocument, handles: Set<UserId> = [], position: DraftEditingPosition? = nil) {
        pendingDraftPosition = nil
        let text = ComposerDocumentWriter(typography: typography, handles: handles).write(document, typedAddresses: position?.typedAddresses ?? [])
        asUndoGroup {
            replace(NSRange(location: 0, length: (string as NSString).length), with: text)
        }
        trailingParagraph = nil
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
        typingAttributes = typography.plainAttributes
        if let position { restoreEditingPosition(position) }
        loadEmoteImages()
    }

    /// Insert only the earlier note. The current text, formatting, selection and
    /// any unfinished markup stay exactly where the person was editing them.
    func prependDraft(_ document: RichDocument, position: DraftEditingPosition?) -> Bool {
        let earlier = ComposerDocumentWriter(typography: typography).write(document, typedAddresses: position?.typedAddresses ?? [])
        guard earlier.length > 0, let storage else { return false }
        let prefix = NSMutableAttributedString(attributedString: earlier)
        let last = ComposerRuns.paragraph(of: earlier, at: earlier.length - 1)
        // A space between two words already joins them. Preserve deliberate
        // line breaks, and always give lists, quotes and code their own lines.
        let continuous = last == nil && paragraph(at: 0) == nil && (earlier.string.hasSuffix(" ") || string.hasPrefix(" "))
        let breaks = max(position?.trailing ?? 0, continuous || string.hasPrefix("\n") ? 0 : 1)
        if breaks > 0 { prefix.append(typography.text(String(repeating: "\n", count: breaks), in: last)) }
        if let leading = position?.leading, leading > 0 {
            prefix.insert(typography.text(String(repeating: "\n", count: leading)), at: 0)
        }
        let before = selectedRange()
        let after = NSRange(location: before.location + prefix.length, length: before.length)
        let size = storage.length + prefix.length
        replace(NSRange(location: 0, length: 0), with: prefix, restoring: before, redoing: after)
        guard storage.length == size else { return false }
        pendingDraftPosition = nil
        setSelectedRange(after)
        loadEmoteImages()
        return true
    }

    /// Inserts the custom emote of `image` over `range` (an autocomplete query) as one undoable edit
    /// the controller hears of (DESIGN.md C57, C58): an attachment whose alt text is the image's body, else its
    /// shortcode, and whose title is the shortcode.
    package func insertEmote(_ image: ImagePackImage, replacing range: NSRange) {
        let block = paragraph(at: range.location)
        let alt = image.body.flatMap { $0.isEmpty ? nil : $0 } ?? image.shortcode
        let emote = typography.attachmentText(EmoteAttachment(source: image.url, alt: alt, title: image.shortcode), in: block)
        insertCompletion(emote, replacing: range)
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
        addBlockAccessibility(to: text, for: range)
        let key = NSAttributedString.Key("AXAttachment")
        for run in ComposerRuns.runs(of: storage, in: range) {
            let element: Any
            switch run.attachment {
            case .emote(let emote): element = emoteElement(emote)
            case .pill(let pill):
                guard case .user(let user) = pill.target else { continue }
                let name = VisibleText.atName(pill.displayText)
                let label = name == user.rawValue ? name : name + ", " + user.rawValue
                element = NSAccessibilityElement.element(withRole: .staticText, frame: .zero, label: label, parent: self)
            default: continue
            }
            let start = run.range.location - range.location
            let span = NSRange(location: max(start, 0), length: min(run.range.length, text.length - max(start, 0)))
            guard span.length > 0 else {
                continue
            }
            text.addAttribute(key, value: element, range: span)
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
            storage?.setAttributedString(ComposerNativeEditor.emptyText())
            undoManager?.removeAllActions()
            trailingParagraph = nil
            typingAttributes = typography.plainAttributes
            didChangeText()
        }
    }

    /// Inserts `document` at the selection, as one undoable edit the controller hears of (pasted HTML, RTF or
    /// Markdown).
    package func insert(_ document: RichDocument) {
        insert(document, preservingFinalBreak: false)
    }

    func insert(_ document: RichDocument, preservingFinalBreak: Bool) {
        let pasted = ComposerSerializer.attributedString(from: document, typography: typography)
        let range = selectedRange()
        let block = replacementParagraph
        let text: NSAttributedString
        if pastingIntoCode {
            // Rich clipboard styles and links have no meaning inside literal code.
            let format = InlineFormat(styles: selectionFormatting.styles, link: nil)
            text = typography.text(Self.plainText(of: pasted), format: format, in: block)
        } else if let block, block.block == .quote || block.block.isListItem,
                  document.blocks.allSatisfy({ if case .paragraph = $0 { true } else { false } }) {
            // Continue the surrounding block on every pasted line, including its depth.
            text = reformatted(pasted, block: block) { $0 }
        } else {
            text = separatedPaste(pasted, replacing: range, preservingFinalBreak: preservingFinalBreak)
        }
        asUserEdit {
            replace(range, with: text, restoring: range)
            setSelectedRange(NSRange(location: range.location + text.length, length: 0))
        }
    }

    /// Block attributes are read from a line's first character. Give pasted blocks
    /// their own lines so neither adjacent piece of the original sentence changes kind.
    private func separatedPaste(_ pasted: NSAttributedString, replacing range: NSRange, preservingFinalBreak: Bool) -> NSAttributedString {
        guard pasted.length > 0 else { return pasted }
        let end = NSMaxRange(range)
        let first = ComposerRuns.paragraph(of: pasted, at: 0)
        let last = ComposerRuns.paragraph(of: pasted, at: pasted.length - 1)
        let prefix = range.location > paragraphRange(at: range.location).location && first != nil
        let suffix = end < NSMaxRange(paragraphRange(at: end)) && (last != nil || preservingFinalBreak)
        guard prefix || suffix else { return pasted }
        let result = NSMutableAttributedString()
        if prefix { result.append(typography.text("\n", in: paragraph(at: range.location))) }
        result.append(pasted)
        if suffix { result.append(typography.text("\n", in: last)) }
        return result
    }

    /// Add a shared message after the draft without replacing a selection. Use
    /// the same trusted destination label as pasting the permalink.
    package func appendMessageLink(_ url: LinkURL) {
        let end = NSRange(location: string.utf16.count, length: 0)
        let block = paragraph(at: end.location)
        let link = NSMutableAttributedString()
        if string.last?.isWhitespace == false { link.append(typography.text(" ", in: block)) }
        if case .codeBlock = block?.block {
            link.append(typography.text(url.rawValue, in: block))
        } else {
            let chip = typography.messageChip(url.rawValue) ?? LinkChipAttachment(url: url)
            link.append(typography.attachmentText(chip, in: block))
        }
        insertCompletion(link, replacing: end)
    }

    /// Inserts a pill for `target` over `range` as one undoable edit.
    package func insertPill(_ target: MentionTarget, displayText: String, replacing range: NSRange, showID: Bool = false) {
        let block = paragraph(at: range.location)
        let attachment = PillAttachment(target: target, displayText: displayText, showID: showID)
        insertCompletion(typography.attachmentText(attachment, in: block), replacing: range)
    }

    /// An accepted emoji or command.
    package func insertCompletion(_ text: String, replacing range: NSRange, command: Bool = false) {
        insertCompletion(typography.text(text, in: paragraph(at: range.location)), replacing: range, command: command)
    }

    /// Leave existing spaces, punctuation and line breaks exactly where the writer put them.
    /// At the end, leave the caret ready for the next word or for punctuation.
    private func insertCompletion(_ text: NSAttributedString, replacing range: NSRange, command: Bool = false) {
        let draft = string
        guard let replaced = Range(range, in: draft) else { return }
        let separates = draft[replaced.upperBound...].first.map {
            command ? !$0.isWhitespace : $0.isLetter || $0.isNumber
        } ?? true
        let inserted = NSMutableAttributedString(attributedString: text)
        if separates { inserted.append(typography.text(" ", in: paragraph(at: range.location))) }
        let caret = range.location + inserted.length
        asUserEdit {
            replace(range, with: inserted)
            setSelectedRange(NSRange(location: caret, length: 0))
        }
        // A command's argument can itself start with punctuation.
        pendingCompletionSpace = separates && !command ? caret : nil
    }

    /// Runs `body`, an edit the user asked the composer for, as one undo group whose sub-edits trigger nothing, then
    /// tells the controller once, so the draft save, autocomplete and composing signals follow it as they follow a
    /// keystroke (ES 1.8.6 rules 8 and 11). Markdown shortcuts use `asUndoGroup` alone: they run inside the reaction
    /// to the keystroke that completed them, which tells the controller itself.
    func asUserEdit(_ body: () -> Void) {
        asUndoGroup {
            editingAsComposer(body)
        }
        speakCaretBlock()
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

    /// Separates an explicit command from the text system's ongoing typing, including in a tracking run loop.
    func asUndoGroup(_ body: () -> Void) {
        breakUndoCoalescing()
        guard let undo = undoManager else {
            body()
            return
        }
        (undo as? TypingUndoManager)?.finishTypingGroup()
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
    func replace(_ range: NSRange, with text: NSAttributedString, restoring selection: NSRange? = nil, redoing after: NSRange? = nil) {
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
                // A paste restores the old selection on Undo and a caret after the new
                // text on Redo. Formatting-only edits keep the selection in both directions.
                view.replace(inserted, with: previous, restoring: after, redoing: selection)
                view.setSelectedRange(selection ?? NSRange(location: inserted.location + previous.length, length: 0))
                view.reportComposerEdit()
            }
            didChangeText()
        }
    }

    /// Sets the attributes of `range` from `transform` of each run's format, as a replacement of the range by the
    /// same characters: the text system registers a replacement's undo at once, so it lands in the enclosing undo
    /// group, where an attribute-only change would be registered later and fall into the next one.
    func reformat(_ range: NSRange, block: ComposerParagraph?, _ transform: (InlineFormat) -> InlineFormat) {
        guard let storage, range.length > 0 else {
            return
        }
        let selection = selectedRange()
        replace(range, with: reformatted(storage.attributedSubstring(from: range), block: block, transform),
                restoring: selection, redoing: selection)
        setSelectedRange(selection)
    }

    /// `text` with each text run's attributes set from `transform` of its format; pills keep theirs.
    func reformatted(_ text: NSAttributedString, block: ComposerParagraph?, _ transform: (InlineFormat) -> InlineFormat) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        for run in ComposerRuns.runs(of: text) {
            if case .none = run.attachment {
                copy.setAttributes(typography.attributes(for: transform(run.beforeCode ?? run.format), in: block), range: run.range)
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

    /// Whether the text ends in an empty line that holds no character (an empty box, or text ending in a line break),
    /// whose block `trailingParagraph` keeps.
    var hasTrailingLine: Bool {
        let text = string as NSString
        return text.length == 0 || ComposerLineReader.isLineSeparator(text.character(at: text.length - 1))
    }

    /// The block and depth of the paragraph holding `location`; the empty last line's are `trailingParagraph`'s.
    func paragraph(at location: Int) -> ComposerParagraph? {
        let text = string as NSString
        if location >= text.length, hasTrailingLine {
            return trailingParagraph
        }
        let paragraph = paragraphRange(at: location)
        guard let storage, paragraph.location < text.length else {
            return trailingParagraph
        }
        return ComposerRuns.paragraph(of: storage, at: paragraph.location)
    }

    func paragraphBlock(at location: Int) -> ComposerBlock? {
        paragraph(at: location)?.block
    }

    /// Gives the paragraph holding `location` a block (or none), keeping each run's inline format. The empty last line
    /// takes it as `trailingParagraph`, an undoable step of the enclosing edit.
    func setBlock(_ block: ComposerParagraph?, ofParagraphAt location: Int) {
        let text = string as NSString
        if location >= text.length, hasTrailingLine {
            setTrailingParagraph(block)
            return
        }
        let paragraph = paragraphRange(at: location)
        let withSeparator = NSRange(location: paragraph.location, length: min(paragraph.length + 1, text.length - paragraph.location))
        reformat(withSeparator, block: block) { $0 }
        typingAttributes = typography.attributes(for: InlineFormat(attributes: typingAttributes), in: block)
    }

    /// Sets the empty last line's block, as a step the enclosing undo group reverts, and gives the typing attributes that
    /// block while the caret stands on that line.
    func setTrailingParagraph(_ paragraph: ComposerParagraph?) {
        let previous = trailingParagraph
        guard previous != paragraph else {
            syncTrailingTypingAttributes()
            return
        }
        trailingParagraph = paragraph
        undoManager?.registerUndo(withTarget: self) { view in
            view.setTrailingParagraph(previous)
            view.blocksChanged()
        }
        syncTrailingTypingAttributes()
        blocksChanged()
        // Leaving an empty block changes the native caret geometry without changing the selection or storage.
        if caretIsOnTrailingLine {
            caretMoved()
        }
    }

    /// The insertion point is on the final paragraph that has no character of its own.
    var caretIsOnTrailingLine: Bool {
        let caret = selectedRange()
        return caret.length == 0 && caret.location >= (storage?.length ?? 0) && hasTrailingLine
    }

    /// While the caret stands on the empty last line, the typing attributes carry that line's block, so what is typed
    /// there joins it and the caret is drawn where its text will start.
    func syncTrailingTypingAttributes() {
        guard caretIsOnTrailingLine else {
            return
        }
        let format = InlineFormat(attributes: typingAttributes)
        typingAttributes = typography.attributes(for: format, in: trailingParagraph)
    }

    /// The lines of the text as the blocks see them: each line's range, without its separator, and its paragraph, the
    /// empty last line included.
    func blockLines() -> [(range: NSRange, paragraph: ComposerParagraph?)] {
        let text = string as NSString
        var lines: [(range: NSRange, paragraph: ComposerParagraph?)] = []
        var start = 0
        var index = 0
        while index < text.length {
            if ComposerLineReader.isLineSeparator(text.character(at: index)) {
                let range = NSRange(location: start, length: index - start)
                lines.append((range, storage.flatMap { ComposerRuns.paragraph(of: $0, at: start) }))
                index += ComposerLineReader.separatorLength(in: text, at: index) - 1
                start = index + 1
            }
            index += 1
        }
        if start < text.length {
            lines.append((NSRange(location: start, length: text.length - start), storage.flatMap { ComposerRuns.paragraph(of: $0, at: start) }))
        } else {
            lines.append((NSRange(location: start, length: 0), trailingParagraph))
        }
        return lines
    }

    /// Installs the measured document and viewport together before asking TextKit to reveal a caret.
    /// Applying the same layout again leaves a manually scrolled editor where the reader put it.
    func placeViewport(in scroll: NSScrollView, textFrame: CGRect, documentHeight: CGFloat) {
        let previous = scroll.frame.size
        let viewport = ComposerNativeEditor.viewport(for: textFrame)
        let clip = scroll.contentView
        // Returning to the recipients can temporarily shorten the editor
        // while it has no caret. Keep the last line if it was in view.
        let followingEnd = viewport.height < previous.height && !holdsFocus &&
            clip.bounds.maxY >= frame.height - 0.5 && selectedRange().location == storage?.length
        if scroll.frame != viewport { scroll.frame = viewport }
        let size = CGSize(width: scroll.contentSize.width, height: max(textFrame.height, documentHeight))
        if minSize.height != textFrame.height { minSize = CGSize(width: 0, height: textFrame.height) }
        // TextKit refines the height of offscreen paragraphs as they come into view. Applying an old
        // estimate again would shrink the document and scroll the last line back underneath the footer.
        if fittedDocumentSize != size || frame.width != size.width || frame.height < textFrame.height {
            fittedDocumentSize = size
            if frame.size != size { setFrameSize(size) }
        }
        var proposed = clip.bounds
        if followingEnd { proposed.origin.y = frame.height - proposed.height }
        let origin = clip.constrainBoundsRect(proposed).origin
        if clip.bounds.origin != origin { clip.scroll(to: origin) }
        if previous != viewport.size, holdsFocus {
            caretToReveal = true
            revealAfterRewrap = true
            needsLayout = true
        }
        restoreDraftViewportIfNeeded()
        revealCaretIfNeeded()
    }

    /// The caret or the selection's end moved, or the text changed: the box shows the caret's whole line, an empty one
    /// too, in this frame (the owner's report of 2026-11-24: after Shift-Return in a list the box scrolled only at the
    /// first letter typed). The one place the box follows its caret: every way the caret moves reaches it through
    /// `setSelectedRanges` or `didChangeText`, and the surface's layout asks again when the box grows or shrinks.
    func caretMoved() {
        pendingDraftPosition = nil
        caretMovedInCommand = true
        guard !typingOneCharacter else {
            return
        }
        caretToReveal = true
        revealCaretIfNeeded()
    }

    /// Scrolls the box so the caret's line lies inside its visible part, once after `caretMoved`: the view first takes
    /// the height of its laid-out text, the empty last line included (a list command edits the text and moves the caret
    /// before the view has grown, which left the new line under the box's edge), then the caret's rectangle is scrolled
    /// into view by the least distance. Nothing when the caret has not moved since, so a person scrolling the box with
    /// the wheel is not pulled back.
    package func revealCaretIfNeeded() {
        guard caretToReveal, !isPerformingCommand, let clip = enclosingScrollView?.contentView, clip.bounds.height > 0 else {
            return
        }
        caretToReveal = false
        let height = max(laidOutHeight(width: frame.width) + textContainerOrigin.y, minSize.height)
        if frame.height < height - 0.25 {
            setFrameSize(NSSize(width: frame.width, height: height))
        }
        // TextKit can revise estimated offscreen paragraph origins when it displays the destination.
        // Read back the insertion rectangle at the new viewport before returning control to the next key.
        for _ in 0..<2 {
            guard let caret = insertionToReveal() else { return }
            if frame.height < caret.maxY {
                setFrameSize(CGSize(width: frame.width, height: TextScaling.roundedUpToHalf(caret.maxY)))
            }
            let visible = clip.bounds
            var line = caret
            // On the last line the box shows the room below it too, as a short draft does.
            if frame.height - caret.maxY < typography.lineHeight(of: nil) { line.size.height = frame.height - caret.minY }
            let rect = clip.convert(line, from: self)
            var target = visible
            if rect.minY < visible.minY {
                target.origin.y = rect.minY
            } else if rect.maxY > visible.maxY {
                target.origin.y = rect.maxY - visible.height
            }
            let origin = clip.constrainBoundsRect(target).origin
            guard origin != visible.origin else { break }
            clip.scroll(to: origin)
            textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }

    /// AppKit supplies the on-screen insertion indicator for a focused text view. Before attachment, and for
    /// the moving end of a selection, ask the text layout manager for that character's line instead.
    private func insertionToReveal() -> NSRect? {
        let selection = selectedRange()
        if selection.length == 0, let window = FormKit.window(of: self), window.firstResponder === self {
            let rect = unionRectInVisibleSelectedRange
            if rect.height > 0 {
                return convert(window.convertFromScreen(rect), from: nil)
            }
        }
        return caretRect(at: NSMaxRange(selection))
    }

    /// The caret's rectangle in the view's coordinates, from TextKit 2's selection segments; `nil` before layout.
    package func caretRect() -> NSRect? {
        caretRect(at: selectedRange().location)
    }

    /// The caret's rectangle at UTF-16 offset `offset`, in the view's coordinates; `nil` before layout.
    func caretRect(at offset: Int) -> NSRect? {
        statistics.layoutPasses &+= 1
        guard let layout = textLayoutManager, let content = textContentStorage,
            let location = content.location(content.documentRange.location, offsetBy: offset),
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
        // Offscreen paragraphs can still have estimated origins after rewrapping. Resolve them before
        // reading the document extent or scrolling to a selection beyond the current viewport.
        layout.ensureLayout(for: layout.documentRange)
        var bottom: CGFloat = 0
        let emptyLast = emptyLastLineSpacing
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let top = fragment.layoutFragmentFrame.minY
            for line in fragment.textLineFragments {
                bottom = max(bottom, top + line.typographicBounds.maxY)
            }
            bottom = max(bottom, fragment.layoutFragmentFrame.maxY + Self.trailingSpacing(of: fragment, emptyLastLine: emptyLast))
            return true
        }
        return bottom + blockEnds.bottom
    }

    /// Where each laid-out line ends, top to bottom, `width` wide, the empty line after a final line break included: the
    /// composer shows whole lines of these, so its clip never slices one (A118).
    package func lineBottoms(width: CGFloat) -> [CGFloat] {
        if abs(frame.width - width) > 0.25 {
            frame.size.width = width
        }
        guard let layout = textLayoutManager else {
            return []
        }
        if string.isEmpty, let trailingParagraph {
            return [blockEnds.top + typography.lineHeight(of: trailingParagraph.block) + blockEnds.bottom]
        }
        layout.ensureLayout(for: layout.documentRange)
        let emptyLast = emptyLastLineSpacing
        var bottoms: [CGFloat] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let lines = fragment.textLineFragments
            // A line reaches down to the next line of its fragment, the last to the fragment's foot, so the spacing
            // below each line belongs to it, but not the space an empty last line keeps above it.
            for (index, line) in lines.enumerated() {
                let nextEmpty = index + 2 == lines.count && lines[index + 1].characterRange.length == 0
                let bottom = index + 1 < lines.count
                    ? frame.minY + lines[index + 1].typographicBounds.minY - (nextEmpty ? emptyLineRoom : 0)
                    : frame.maxY + Self.trailingSpacing(of: fragment, emptyLastLine: emptyLast)
                bottoms.append(max(bottom, frame.minY + line.typographicBounds.maxY, bottoms.last ?? 0))
            }
            return true
        }
        // The room a block keeps at the text's ends, which the fragments leave out.
        return bottoms.enumerated().map { index, bottom in bottom + blockEnds.top + (index == bottoms.count - 1 ? blockEnds.bottom : 0) }
    }

    /// The line spacing a paragraph keeps below its last line, which TextKit leaves out of the fragment's frame: the
    /// composer's paragraphs put half their room there (`ComposerTypography.paragraphStyle(for:)`). An empty last line
    /// TextKit lays out in the fragment before it keeps its own block's room, `emptyLastLine`.
    static func trailingSpacing(of fragment: NSTextLayoutFragment, emptyLastLine: CGFloat) -> CGFloat {
        let lines = fragment.textLineFragments
        if lines.count > 1, let last = lines.last, last.characterRange.length == 0 {
            return emptyLastLine
        }
        guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0 else { return 0 }
        let style = paragraph.attributedString.rulerAttributes(in: NSRange(location: 0, length: 1))[.paragraphStyle] as? NSParagraphStyle
        return style?.lineSpacing ?? 0
    }

    /// The room an empty last line keeps below it, its block's.
    var emptyLastLineSpacing: CGFloat {
        typography.paragraphStyle(for: blockMarks().lines.last?.paragraph).lineSpacing
    }

    /// What the caret's line is, for the Return rules.
    func caretLine() -> CaretLine {
        let location = selectedRange().location
        let range = paragraphRange(at: location)
        let line = (string as NSString).substring(with: range)
        let paragraph = paragraph(at: location)
        switch paragraph?.block {
        case .codeBlock: return line == "```" ? .insideCodeBlock(.closingFence) : .insideCodeBlock(.code)
        case .bulletedItem, .numberedItem: return .listItem(ListNesting(depth: paragraph?.depth ?? 0, canIndent: canIndent(lineAt: location)))
        case .quote: return .quote
        case .divider: return .divider
        case .heading: return .ordinary
        case .none:
            guard case .convert(let shortcut) = MarkdownShortcuts.blockShortcut(in: line, typed: "\n", settings: shortcutSettings),
                case .codeBlock(let language) = shortcut.block, opaqueRanges(in: range).isEmpty
            else {
                return .ordinary
            }
            return .codeFence(language)
        }
    }

    /// Where the caret stands in its line and block, for the block keys; with text selected, `middle`.
    func caretPlace() -> CaretPlace {
        let selection = selectedRange()
        guard selection.length == 0 else {
            return .middle
        }
        let lines = blockLines()
        guard let index = lineIndex(of: selection.location, in: lines) else {
            return .middle
        }
        let line = lines[index]
        let kind = line.paragraph?.block
        let sameBlock = { (other: Int) -> Bool in
            guard lines.indices.contains(other), let kind, let neighbour = lines[other].paragraph,
                neighbour.quoted == line.paragraph?.quoted
            else {
                return false
            }
            return neighbour.block.isSameKind(as: kind)
        }
        return CaretPlace(
            lineIsEmpty: line.range.length == 0, atLineStart: selection.location == line.range.location,
            atDocumentEnd: selection.location >= (string as NSString).length, firstLineOfBlock: !sameBlock(index - 1),
            lastLineOfBlock: !sameBlock(index + 1), lineAboveIsEmpty: sameBlock(index - 1) && lines[index - 1].range.length == 0,
            keepsEmptyQuoteLine: line.paragraph?.keepsEmptyQuoteLine == true && index > 0 && lines[index - 1].paragraph?.isInQuote == true)
    }

    /// The index of the line holding `location` in `lines`.
    private func lineIndex(of location: Int, in lines: [(range: NSRange, paragraph: ComposerParagraph?)]) -> Int? {
        lines.lastIndex { $0.range.location <= location }
    }

    /// Whether the list item holding `location` can nest one level deeper: the line before it is a list item at least
    /// as deep, so the nested list has an item to belong to, and the item is above the deepest level.
    func canIndent(lineAt location: Int) -> Bool {
        let lines = blockLines()
        guard let index = lineIndex(of: location, in: lines), index > 0, let item = lines[index].paragraph, item.block.isListItem,
            item.depth < ComposerParagraph.maximumDepth, let above = lines[index - 1].paragraph, above.block.isListItem
        else {
            return false
        }
        return above.depth >= item.depth
    }

    /// The new-line key: a new line in the same block, as Slack's box continues them (DESIGN.md 3.11.12): a list's next
    /// item at the same depth (a numbered list counts on by itself), a quote's or a code block's next line; a heading's
    /// next line is plain. One undo step.
    func insertComposerNewline() {
        let caret = selectedRange()
        let paragraph = paragraph(at: caret.location)
        // Moving the insertion point makes TextKit inherit the unstyled separator.
        let carried = Self.carriedFormat(typingAttributes)
        let continued: ComposerParagraph? =
            switch paragraph?.block {
            case .heading, .divider, .none: nil
            case .quote: paragraph.map { ComposerParagraph(.quote, depth: $0.depth) }
            case .bulletedItem, .numberedItem, .codeBlock: paragraph
            }
        asUserEdit {
            let newline = typography.text("\n", in: paragraph)
            replace(caret, with: newline)
            setSelectedRange(NSRange(location: caret.location + 1, length: 0))
            let location = caret.location + 1
            if location >= (string as NSString).length {
                setTrailingParagraph(continued)
            } else if continued != paragraph, continued == nil || self.paragraph(at: location) == paragraph {
                setBlock(continued, ofParagraphAt: location)
            }
            typingAttributes = typography.attributes(for: carried, in: continued)
        }
    }

    /// The inline format that carries over a line break: the typing format without its link.
    private static func carriedFormat(_ attributes: [NSAttributedString.Key: Any]) -> InlineFormat {
        var format = InlineFormat(attributes: attributes)
        format.link = nil
        return format
    }

    /// The caret's line leaves its block and becomes plain, or a quote line for a list item or code inside a quote (the
    /// new-line key on an empty item, on an empty last line of a quote or code block; Down or Right on that line). One
    /// undo step.
    func leaveBlock() {
        let location = selectedRange().location
        let outside = paragraph(at: location)?.outside
        asUserEdit {
            setBlock(outside, ofParagraphAt: location)
            // Leaving a block starts fresh, even if the last item ended in inline code.
            typingAttributes = typography.attributes(for: .plain, in: outside)
        }
    }

    /// The new-line key on a code block's second empty last line: the empty line above goes, and the caret's line becomes
    /// plain, so the block ends at its last line of code. One undo step.
    func leaveCodeBlock() {
        let caret = selectedRange().location
        guard caret > 0 else {
            leaveBlock()
            return
        }
        let outside = paragraph(at: caret)?.outside
        asUserEdit {
            replace(NSRange(location: caret - 1, length: 1), with: ComposerNativeEditor.emptyText())
            setSelectedRange(NSRange(location: caret - 1, length: 0))
            setBlock(outside, ofParagraphAt: caret - 1)
            typingAttributes = typography.attributes(for: .plain, in: outside)
        }
    }

    /// A plain line after the block the caret ends (Down or Right at the end of a quote or code block), with the caret
    /// on it. One undo step.
    func leaveBlockAfter() {
        let end = (string as NSString).length
        let paragraph = paragraph(at: end)
        asUserEdit {
            replace(NSRange(location: end, length: 0), with: typography.text("\n", in: paragraph))
            setSelectedRange(NSRange(location: end + 1, length: 0))
            setTrailingParagraph(nil)
            typingAttributes = typography.plainAttributes
        }
    }

    /// Backspace at the start of an empty item, a quote's first line or an empty code block: the line loses its block
    /// and keeps its text. One undo step.
    func removeBlock() {
        leaveBlock()
    }

    /// Tab in a list: every selected item that can nest goes one level deeper. One undo step.
    func indentItems() {
        moveItems(by: 1)
    }

    /// Shift-Tab in a list, or the new-line key on an empty nested item: every selected nested item moves out one level.
    /// One undo step.
    func outdentItems() {
        moveItems(by: -1)
    }

    /// Moves the selected list items `step` levels, each only as far as the list allows.
    private func moveItems(by step: Int) {
        let selection = selectedRange()
        let lines = blockLines()
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        guard let first = lineIndex(of: selection.location, in: lines), let last = lineIndex(of: end, in: lines), first <= last else {
            return
        }
        asUserEdit {
            // Use the original hierarchy even when several selected siblings move together.
            // A bullet promoted into a numbered list must continue the parent's numbering.
            var ancestors: [ComposerParagraph] = []
            for index in 0...last {
                let line = lines[index]
                guard let item = line.paragraph, item.block.isListItem else {
                    ancestors.removeAll()
                    continue
                }
                while let previous = ancestors.last, previous.depth >= item.depth || previous.quoted != item.quoted {
                    ancestors.removeLast()
                }
                let parent = ancestors.last
                ancestors.append(item)
                guard index >= first else { continue }
                let moved: ComposerParagraph
                if step > 0 {
                    guard canIndent(lineAt: line.range.location) else { continue }
                    moved = item.at(depth: item.depth + 1)
                } else {
                    guard item.depth > 0 else { continue }
                    moved = item.becoming(parent?.block ?? item.block, depth: item.depth - 1)
                }
                setBlock(moved, ofParagraphAt: line.range.location)
            }
            setSelectedRange(selection)
            syncTrailingTypingAttributes()
        }
    }

    /// Return on a fence line: the line becomes an empty code block in `language`, an edit the controller hears of.
    func openCodeBlock(_ language: CodeLanguage) {
        let range = paragraphRange(at: selectedRange().location)
        let code = ComposerParagraph(.codeBlock(language), quoted: paragraph(at: range.location)?.isInQuote == true)
        asUserEdit {
            replace(range, with: typography.text("", in: code))
            setSelectedRange(NSRange(location: range.location, length: 0))
            setBlock(code, ofParagraphAt: range.location)
        }
    }

    /// Return on a closing fence: the fence goes and the line continues as plain text, an edit the controller hears
    /// of.
    func closeCodeBlock() {
        let range = paragraphRange(at: selectedRange().location)
        let outside = paragraph(at: range.location)?.outside
        asUserEdit {
            replace(range, with: typography.text("", in: outside))
            setSelectedRange(NSRange(location: range.location, length: 0))
            setBlock(outside, ofParagraphAt: range.location)
        }
    }
}
