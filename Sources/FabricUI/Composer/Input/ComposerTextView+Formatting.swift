package import AppKit
package import FabricRichText

/// The Format menu's composer actions (ES 1.8.8): the ones the text system has no standard action for. Bold,
/// italic and underline are the text system's own `addFontTrait:` and `underline:`, which edit the same attributes
/// the serializer reads. Each action is one undoable edit; with an empty selection the inline ones change the
/// typing attributes instead. Every edit of the text is one the controller hears of, as after a keystroke.
extension ComposerTextView {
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

    /// Makes `range` a link to `url`, as one undoable edit.
    package func applyLink(_ url: LinkURL, to range: NSRange) {
        let block = paragraphBlock(at: range.location)
        asUserEdit {
            reformat(range, block: block) { format in
                var linked = format
                linked.link = url
                return linked
            }
        }
    }

    /// Adds `style` to the selection, or removes it when every selected run has it.
    private func toggleInline(_ style: InlineStyle) {
        let range = selectedRange()
        guard range.length > 0, let storage else {
            var format = InlineFormat(attributes: typingAttributes)
            format.styles.formSymmetricDifference([style])
            typingAttributes = typography.attributes(for: format, in: paragraphBlock(at: range.location))
            return
        }
        let everyRunHasIt = ComposerRuns.runs(of: storage, in: range).allSatisfy { run in
            if case .none = run.attachment { run.format.styles.contains(style) } else { true }
        }
        asUserEdit {
            for paragraph in paragraphs(in: range) {
                reformat(NSIntersectionRange(paragraph, range), block: paragraphBlock(at: paragraph.location)) { format in
                    var changed = format
                    if everyRunHasIt { changed.styles.remove(style) } else { changed.styles.insert(style) }
                    return changed
                }
            }
            setSelectedRange(range)
        }
    }

    /// Gives the selected paragraphs `block`, or makes them plain when all of them already have it.
    private func toggleBlock(_ block: ComposerBlock) {
        let range = selectedRange()
        let selected = paragraphs(in: range)
        let allHaveIt = selected.allSatisfy { paragraphBlock(at: $0.location).map { Self.sameKind($0, block) } ?? false }
        asUserEdit {
            for paragraph in selected {
                setBlock(allHaveIt ? nil : block, ofParagraphAt: paragraph.location)
            }
            setSelectedRange(range)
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

    /// Whether two blocks are of one kind, whatever their list start or language.
    private static func sameKind(_ lhs: ComposerBlock, _ rhs: ComposerBlock) -> Bool {
        switch (lhs, rhs) {
        case (.bulletedItem, .bulletedItem), (.numberedItem, .numberedItem), (.quote, .quote), (.codeBlock, .codeBlock), (.heading, .heading): true
        case (.bulletedItem, _), (.numberedItem, _), (.quote, _), (.codeBlock, _), (.heading, _): false
        }
    }
}
