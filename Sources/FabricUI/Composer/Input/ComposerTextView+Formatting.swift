package import AppKit
package import FabricRichText

/// The Format menu's composer actions (ES 1.8.8): the ones the text system has no standard action for. The menu's
/// Bold, Italic and Underline are the text system's own `addFontTrait:` and `underline:`, which edit the same
/// attributes the serializer reads; the formatting row's cells toggle the same styles directly, so they never depend
/// on which responder the font manager reaches. Each action is one undoable edit; with an empty selection the inline ones change the
/// typing attributes instead. Every edit of the text is one the controller hears of, as after a keystroke.
extension ComposerTextView {
    /// Does what `format`'s Format menu item does, as a formatting cell of a message box or an edit in place does.
    package func applyFormat(_ format: ComposerFormat, sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        switch format {
        case .bold: toggleComposerBold(sender)
        case .italic: toggleComposerItalic(sender)
        case .underline: toggleComposerUnderline(sender)
        case .strikethrough: toggleComposerStrikethrough(sender)
        case .link: insertComposerLink(sender)
        case .bulletedList: toggleComposerBulletedList(sender)
        case .numberedList: toggleComposerNumberedList(sender)
        case .quote: toggleComposerQuote(sender)
        case .inlineCode: toggleComposerInlineCode(sender)
        case .codeBlock: toggleComposerCodeBlock(sender)
        case .divider: insertComposerDivider(sender)
        }
    }

    /// Text typed or pasted onto a divider's line goes to a plain line after it, as Slack's box never writes on a divider.
    func moveTextOffDivider() {
        let caret = selectedRange()
        let line = paragraphRange(at: caret.location)
        guard line.length > 0, paragraph(at: line.location)?.block == .divider else {
            return
        }
        asUndoGroup {
            replace(NSRange(location: line.location, length: 0), with: typography.text("\n", in: ComposerParagraph(.divider)))
            setBlock(nil, ofParagraphAt: line.location + 1)
            setSelectedRange(NSRange(location: caret.location + 1, length: caret.length))
            typingAttributes = typography.plainAttributes
        }
    }

    /// A divider below the caret's line, or in place of an empty plain or quote line, with the caret on a line after it,
    /// as Slack's Divider button adds one: plain, or a quote line inside a quote. One undo step.
    @objc package func insertComposerDivider(_ sender: Any?) {
        let caret = selectedRange()
        let line = paragraphRange(at: caret.location)
        let length = (string as NSString).length
        let current = paragraph(at: line.location)
        let replacing = line.length == 0 && (current == nil || current?.block == .quote)
        let end = NSMaxRange(line)
        let divider = ComposerParagraph(.divider)
        // Inside a quote the divider splits it and the line after stays quoted, as in Slack's box.
        let after: ComposerParagraph? = current?.block == .quote ? current : current?.outside
        asUserEdit {
            let inserted = NSMutableAttributedString()
            if !replacing {
                inserted.append(typography.text("\n", in: current))
            }
            inserted.append(typography.text("\n", in: divider))
            replace(NSRange(location: end, length: 0), with: inserted)
            let dividerLine = replacing ? line.location : end + 1
            setBlock(divider, ofParagraphAt: dividerLine)
            let next = dividerLine + 1
            if end >= length {
                setTrailingParagraph(after)
            } else {
                setBlock(after, ofParagraphAt: next)
            }
            setSelectedRange(NSRange(location: next, length: 0))
            typingAttributes = typography.attributes(for: .plain, in: after)
        }
    }

    /// Strikethrough on or off.
    @objc package func toggleComposerStrikethrough(_ sender: Any?) {
        toggleInline(.strikethrough)
    }

    /// Inline code on or off.
    @objc package func toggleComposerInlineCode(_ sender: Any?) {
        toggleInline(.code)
    }

    /// Asks the controller for a link on the selection.
    @objc package func insertComposerLink(_ sender: Any?) {
        guard !formatsCoveringSelection().contains(.codeBlock) else { return }
        actions?.composer(self, requestsLinkFor: selectedRange())
    }

    /// Quote on or off for the selected paragraphs.
    @objc package func toggleComposerQuote(_ sender: Any?) {
        toggleBlock(.quote)
    }

    /// A bulleted list on or off for the selected paragraphs.
    @objc package func toggleComposerBulletedList(_ sender: Any?) {
        toggleBlock(.bulletedItem)
    }

    /// A numbered list on or off for the selected paragraphs.
    @objc package func toggleComposerNumberedList(_ sender: Any?) {
        toggleBlock(.numberedItem(.one))
    }

    /// A code block on or off for the selected paragraphs.
    @objc package func toggleComposerCodeBlock(_ sender: Any?) {
        toggleBlock(.codeBlock(.unspecified))
    }

    /// Bold on or off, as ⌘B: one undoable edit of the selection, or the typing attributes with nothing selected.
    @objc package func toggleComposerBold(_ sender: Any?) {
        // Slack offers no Bold inside a heading, which is already heavy.
        guard paragraphStyleCoveringSelection() == .paragraph else { return }
        toggleInline(.bold)
    }

    /// Italic on or off, as ⌘I.
    @objc package func toggleComposerItalic(_ sender: Any?) {
        toggleInline(.italic)
    }

    /// Underline on or off, as ⌘U.
    @objc package func toggleComposerUnderline(_ sender: Any?) {
        toggleInline(.underline)
    }

    /// A whole draft can start in a quote or list without the replacement
    /// belonging to it. Keep the block only when it covers the entire draft.
    var replacementParagraph: ComposerParagraph? {
        let range = selectedRange()
        guard let first = paragraph(at: range.location) else { return nil }
        guard range.location == 0, range.length > 0, range.length == (string as NSString).length else { return first }
        for line in paragraphs(in: range).dropFirst() {
            guard let next = paragraph(at: line.location), next.quoted == first.quoted,
                  next.block.isSameKind(as: first.block) else { return nil }
        }
        return first
    }

    /// Plain pasted text follows the same active styles the toolbar shows.
    var selectionFormatting: (styles: Set<InlineStyle>, linked: Bool) {
        let range = selectedRange()
        var styles: Set<InlineStyle>
        let linked: Bool
        if range.length > 0, let storage {
            let selection = ComposerRuns.runs(of: storage, in: range)
            let runs = selection.filter { run in
                // Separators carry paragraph attributes, never the visible inline styles.
                guard case .none = run.attachment else { return false }
                if case .codeBlock = run.paragraph?.block { return false }
                return !run.text.allSatisfy(\.isNewline)
            }
            styles = runs.first?.format.styles ?? []
            for run in runs.dropFirst() {
                styles.formIntersection(run.format.styles)
            }
            // A heading is already bold and Roboto Mono has no bold or italic.
            // Only the runs that can change should decide the next toggle.
            for style in [InlineStyle.bold, .italic] {
                let eligible = runs.filter { !$0.format.styles.contains(.code) && !(style == .bold && ($0.paragraph?.block).isHeading) }
                if !eligible.isEmpty && eligible.allSatisfy({ $0.format.styles.contains(style) }) {
                    styles.insert(style)
                }
            }
            if range.length == 1, case .linkChip = selection.first?.attachment {
                linked = true
            } else if let url = runs.first?.format.link {
                linked = runs.count == selection.count && runs.allSatisfy { $0.format.link == url }
            } else {
                linked = false
            }
        } else {
            let format = InlineFormat(attributes: typingAttributes)
            styles = format.styles
            linked = format.link != nil && link(containing: range) != nil
        }
        return (styles, linked)
    }

    /// The styles and blocks shared by the entire selection or active at the caret.
    package func formatsCoveringSelection() -> Set<ComposerFormat> {
        let range = selectedRange()
        let (styles, linked) = selectionFormatting
        var formats: Set<ComposerFormat> = linked ? [.link] : []
        let inline: [(InlineStyle, ComposerFormat)] = [(.bold, .bold), (.italic, .italic), (.underline, .underline), (.strikethrough, .strikethrough), (.code, .inlineCode)]
        for (style, format) in inline where styles.contains(style) {
            formats.insert(format)
        }
        let selected = paragraphs(in: range).map { paragraph(at: $0.location) }
        let kinds: [(ComposerBlock, ComposerFormat)] = [
            (.bulletedItem, .bulletedList), (.numberedItem(.one), .numberedList), (.quote, .quote), (.codeBlock(.unspecified), .codeBlock),
        ]
        for (block, format) in kinds where selected.allSatisfy({ Self.has(block, $0) }) {
            formats.insert(format)
        }
        return formats
    }

    /// The Paragraph menu's style of the selection: a heading's size where every selected paragraph is a heading of that
    /// level, else Paragraph.
    package func paragraphStyleCoveringSelection() -> ComposerParagraphStyle {
        let levels = paragraphs(in: selectedRange()).map { paragraph -> HeadingLevel? in
            if case .heading(let level) = paragraphBlock(at: paragraph.location) { level } else { nil }
        }
        guard let first = levels.first, let level = first, levels.allSatisfy({ $0 == level }) else {
            return .paragraph
        }
        return ComposerParagraphStyle(heading: level)
    }

    /// Gives the selected paragraphs `style` as one undoable edit: a heading of its size in place of each paragraph's
    /// block, or, for Paragraph, plain text in place of a heading, a list item, quote or code line staying as it is.
    package func setParagraphStyle(_ style: ComposerParagraphStyle) {
        guard isEditable, !hasMarkedText() else { return }
        let range = selectedRange()
        let selected = paragraphs(in: range)
        asUserEdit {
            for paragraph in selected {
                if let level = style.heading {
                    setBlock(ComposerParagraph(.heading(level)), ofParagraphAt: paragraph.location)
                } else if case .heading = paragraphBlock(at: paragraph.location) {
                    setBlock(nil, ofParagraphAt: paragraph.location)
                }
            }
            setSelectedRange(range)
            syncTrailingTypingAttributes()
        }
    }

    /// Look through changes in font and emphasis within a label, stopping at an address change, an
    /// attachment or a paragraph boundary. A caret beside a link can still insert a new link.
    func link(containing selection: NSRange) -> (range: NSRange, url: LinkURL)? {
        guard let storage, selection.location < storage.length else { return nil }
        let line = paragraphRange(at: selection.location)
        guard NSMaxRange(selection) <= NSMaxRange(line) else { return nil }
        let runs = ComposerRuns.runs(of: storage, in: line)
        guard let index = runs.firstIndex(where: { NSLocationInRange(selection.location, $0.range) }) else { return nil }
        if case .linkChip(let url) = runs[index].attachment {
            return selection.length == 1 ? (selection, url) : nil
        }
        guard let url = runs[index].format.link else { return nil }
        var first = index
        var last = index
        while first > 0, runs[first - 1].format.link == url { first -= 1 }
        while last + 1 < runs.count, runs[last + 1].format.link == url { last += 1 }
        let range = NSUnionRange(runs[first].range, runs[last].range)
        guard NSMaxRange(selection) <= NSMaxRange(range), selection.length > 0 || selection.location > range.location else { return nil }
        return (range, url)
    }

    /// The sheet leaves the caret after the label, typing on unlinked.
    package func insertLink(_ url: LinkURL, text: String, replacing range: NSRange) {
        changeLink(to: url, showing: text.isEmpty ? url.rawValue : text, in: range, selectLabel: false)
        var after = InlineFormat(attributes: typingAttributes)
        after.link = nil
        typingAttributes = typography.attributes(for: after, in: paragraph(at: selectedRange().location))
    }

    func removeLink(in range: NSRange) {
        changeLink(to: nil, showing: plainText(in: range), in: range, selectLabel: true)
    }

    /// The plain text of `range`, each pill its display text; empty for an empty or out-of-bounds range.
    package func plainText(in range: NSRange) -> String {
        guard let storage, range.length > 0, NSMaxRange(range) <= storage.length else {
            return ""
        }
        return Self.plainText(of: storage.attributedSubstring(from: range))
    }

    /// Pasting an address over linked text updates the same destination as the sheet.
    package func applyLink(_ url: LinkURL, to selection: NSRange) {
        let existing = link(containing: selection)
        let range = existing?.range ?? selection
        let words = plainText(in: range)
        changeLink(to: url, showing: words == existing?.url.rawValue ? url.rawValue : words, in: range, selectLabel: true)
    }

    private func changeLink(to url: LinkURL?, showing words: String, in range: NSRange, selectLabel: Bool) {
        guard let storage, NSMaxRange(range) <= storage.length else { return }
        let original = selectedRange()
        let runs = ComposerRuns.runs(of: storage, in: range)
        let block = range == original ? replacementParagraph : paragraph(at: range.location)
        let text: NSAttributedString
        if range.length == 1, case .linkChip = runs.first?.attachment {
            // A chip owns its address. Changing the text attributes on it would still send the old address.
            if let url, words == url.rawValue {
                text = typography.attachmentText(LinkChipAttachment(url: url), in: block)
            } else {
                var format = InlineFormat.plain
                format.setLink(url, showing: words)
                text = typography.text(words, format: format, in: block)
            }
        } else if range.length == 0 || plainText(in: range) != words {
            var format = runs.first?.format ?? InlineFormat(attributes: typingAttributes)
            format.setLink(url, showing: words)
            text = typography.text(words, format: format, in: block)
        } else {
            let formatted = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            for run in runs {
                guard case .none = run.attachment, !run.text.allSatisfy(\.isNewline) else { continue }
                if case .codeBlock = run.paragraph?.block { continue }
                var linked = run.beforeCode ?? run.format
                linked.setLink(url, showing: words)
                let local = NSRange(location: run.range.location - range.location, length: run.range.length)
                formatted.setAttributes(typography.attributes(for: linked, in: run.paragraph), range: local)
            }
            text = formatted
        }
        let inserted = NSRange(location: range.location, length: text.length)
        let after = selectLabel ? inserted : NSRange(location: NSMaxRange(inserted), length: 0)
        asUserEdit {
            replace(range, with: text, restoring: original, redoing: after)
            setSelectedRange(after)
        }
    }

    /// Adds `style` to the selection, or removes it when every selected run has it.
    private func toggleInline(_ style: InlineStyle) {
        let range = selectedRange()
        guard range.length > 0 else {
            if case .codeBlock = paragraphBlock(at: range.location) { return }
            var format = InlineFormat(attributes: typingAttributes)
            if format.styles.contains(.code), style == .bold || style == .italic { return }
            format.styles.formSymmetricDifference([style])
            typingAttributes = typography.attributes(for: format, in: paragraph(at: range.location))
            return
        }
        let styles = selectionFormatting.styles
        if styles.contains(.code), style == .bold || style == .italic { return }
        let everyRunHasIt = styles.contains(style)
        asUserEdit {
            for paragraph in paragraphs(in: range) {
                let block = paragraphBlock(at: paragraph.location)
                if case .codeBlock = block { continue }
                if style == .bold, block.isHeading { continue }
                reformat(NSIntersectionRange(paragraph, range), block: self.paragraph(at: paragraph.location)) { format in
                    if format.styles.contains(.code), style == .bold || style == .italic { return format }
                    var changed = format
                    if everyRunHasIt { changed.styles.remove(style) } else { changed.styles.insert(style) }
                    return changed
                }
            }
            setSelectedRange(range)
        }
    }

    /// Gives the selected paragraphs `block`, or makes them plain when all of them already have it. A list item turned
    /// into the other kind of list keeps its depth; everything else starts at the top level.
    private func toggleBlock(_ block: ComposerBlock) {
        let range = selectedRange()
        let selected = paragraphs(in: range)
        let current = selected.map { paragraph(at: $0.location) }
        let allHaveIt = current.allSatisfy { Self.has(block, $0) }
        asUserEdit {
            for (paragraph, now) in zip(selected, current) {
                setBlock(Self.toggled(now, block, off: allHaveIt), ofParagraphAt: paragraph.location)
            }
            setSelectedRange(range)
            syncTrailingTypingAttributes()
        }
    }

    /// Whether `paragraph` shows `block`'s button pressed: a list item or code line inside a quote has the quote too.
    static func has(_ block: ComposerBlock, _ paragraph: ComposerParagraph?) -> Bool {
        guard let paragraph else {
            return false
        }
        return block == .quote ? paragraph.isInQuote : paragraph.block.isSameKind(as: block)
    }

    /// What `paragraph` becomes when the toolbar turns `block` on or off. Lists and code go into and out of a quote and
    /// keep their kind; a list or code line taken off inside a quote stays a quote line.
    static func toggled(_ paragraph: ComposerParagraph?, _ block: ComposerBlock, off: Bool) -> ComposerParagraph? {
        if block == .quote {
            if off {
                return paragraph?.quoted == true ? paragraph.map { ComposerParagraph($0.block, depth: $0.depth) } : nil
            }
            if let paragraph, paragraph.isInQuote || paragraph.block.canSitInQuote {
                return ComposerParagraph(paragraph.block, depth: paragraph.depth, quoted: true)
            }
            return ComposerParagraph(.quote)
        }
        if off {
            return paragraph?.outside
        }
        let depth = block.isListItem && paragraph?.block.isListItem == true ? paragraph?.depth ?? 0 : 0
        return ComposerParagraph(block, depth: depth, quoted: paragraph?.isInQuote == true)
    }

    /// The paragraphs `range` touches, without their separators.
    private func paragraphs(in range: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        let text = string as NSString
        var location = range.location
        repeat {
            let paragraph = paragraphRange(at: location)
            result.append(paragraph)
            let end = NSMaxRange(paragraph)
            guard end < text.length else { break }
            location = end + ComposerLineReader.separatorLength(in: text, at: end)
        } while location < NSMaxRange(range)
        return result
    }
}
