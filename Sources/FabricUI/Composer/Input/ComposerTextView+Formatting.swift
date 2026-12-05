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

    /// The formats covering the selection, which the formatting row shows pressed: each inline style and the link
    /// that every selected run of text has (with nothing selected, the typing attributes'), and the block every
    /// selected paragraph has.
    package func formatsCoveringSelection() -> Set<ComposerFormat> {
        let range = selectedRange()
        var styles: Set<InlineStyle>
        let linked: Bool
        if range.length > 0, let storage {
            let runs = ComposerRuns.runs(of: storage, in: range).filter { run in
                if case .none = run.attachment { true } else { false }
            }
            styles = runs.first?.format.styles ?? []
            for run in runs.dropFirst() {
                styles.formIntersection(run.format.styles)
            }
            linked = !runs.isEmpty && runs.allSatisfy { $0.format.link != nil }
        } else {
            let format = InlineFormat(attributes: typingAttributes)
            styles = format.styles
            linked = format.link != nil
        }
        var formats: Set<ComposerFormat> = linked ? [.link] : []
        let inline: [(InlineStyle, ComposerFormat)] = [(.bold, .bold), (.italic, .italic), (.underline, .underline), (.strikethrough, .strikethrough), (.code, .inlineCode)]
        for (style, format) in inline where styles.contains(style) {
            formats.insert(format)
        }
        let blocks = paragraphs(in: range).map { paragraphBlock(at: $0.location) }
        let kinds: [(ComposerBlock, ComposerFormat)] = [
            (.bulletedItem, .bulletedList), (.numberedItem(.one), .numberedList), (.quote, .quote), (.codeBlock(.unspecified), .codeBlock),
        ]
        for (block, format) in kinds where blocks.allSatisfy({ $0.map { $0.isSameKind(as: block) } ?? false }) {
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

    /// Puts a link to `url` showing `text` (the address when `text` is empty) in place of `range`, as one undoable edit,
    /// and leaves the caret after it, typing on unlinked. When `text` is what `range` already shows, its formatting is
    /// kept and the link added to it; other words replace it in the range's formatting.
    package func insertLink(_ url: LinkURL, text: String, replacing range: NSRange) {
        guard let storage, NSMaxRange(range) <= storage.length else {
            return
        }
        let shown = text.isEmpty ? url.rawValue : text
        let block = paragraph(at: range.location)
        let keepsWords = range.length > 0 && plainText(in: range) == shown
        let start = ComposerRuns.runs(of: storage, in: range).first?.format ?? InlineFormat(attributes: typingAttributes)
        asUserEdit {
            if keepsWords {
                reformat(range, block: block) { format in
                    var linked = format
                    linked.link = url
                    return linked
                }
            } else {
                var linked = start
                linked.link = url
                replace(range, with: typography.text(shown, format: linked, in: block))
            }
            setSelectedRange(NSRange(location: range.location + (shown as NSString).length, length: 0))
        }
        var after = InlineFormat(attributes: typingAttributes)
        after.link = nil
        typingAttributes = typography.attributes(for: after, in: paragraph(at: selectedRange().location))
    }

    /// The plain text of `range`, each pill its display text; empty for an empty or out-of-bounds range.
    package func plainText(in range: NSRange) -> String {
        guard let storage, range.length > 0, NSMaxRange(range) <= storage.length else {
            return ""
        }
        return Self.plainText(of: storage.attributedSubstring(from: range))
    }

    /// Makes `range` a link to `url`, as one undoable edit.
    package func applyLink(_ url: LinkURL, to range: NSRange) {
        asUserEdit {
            for paragraph in paragraphs(in: range) {
                reformat(NSIntersectionRange(range, paragraph), block: self.paragraph(at: paragraph.location)) { format in
                    var linked = format
                    linked.link = url
                    return linked
                }
            }
            setSelectedRange(range)
        }
    }

    /// Adds `style` to the selection, or removes it when every selected run has it.
    private func toggleInline(_ style: InlineStyle) {
        let range = selectedRange()
        guard range.length > 0, let storage else {
            var format = InlineFormat(attributes: typingAttributes)
            format.styles.formSymmetricDifference([style])
            typingAttributes = typography.attributes(for: format, in: paragraph(at: range.location))
            return
        }
        let everyRunHasIt = ComposerRuns.runs(of: storage, in: range).allSatisfy { run in
            if case .none = run.attachment { run.format.styles.contains(style) } else { true }
        }
        asUserEdit {
            for paragraph in paragraphs(in: range) {
                reformat(NSIntersectionRange(paragraph, range), block: self.paragraph(at: paragraph.location)) { format in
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
        let allHaveIt = selected.allSatisfy { paragraphBlock(at: $0.location).map { $0.isSameKind(as: block) } ?? false }
        asUserEdit {
            for paragraph in selected {
                let depth = block.isListItem ? (self.paragraph(at: paragraph.location)?.depth ?? 0) : 0
                setBlock(allHaveIt ? nil : ComposerParagraph(block, depth: depth), ofParagraphAt: paragraph.location)
            }
            setSelectedRange(range)
            syncTrailingTypingAttributes()
        }
    }

    /// The paragraphs `range` touches, without their separators.
    private func paragraphs(in range: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        var location = range.location
        repeat {
            let paragraph = paragraphRange(at: location)
            result.append(paragraph)
            location = paragraph.location + paragraph.length + 1
        } while location < range.location + range.length && location <= (string as NSString).length
        return result
    }
}
