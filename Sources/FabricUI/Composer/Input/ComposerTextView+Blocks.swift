internal import AppKit
package import FabricComponents
internal import FabricRichText
internal import FabricStrings

/// The blocks as the person meets them besides the text: the marks drawn for them, what VoiceOver says of the caret's
/// block, Slack's format keys, and the Edit menu's spelling items, which follow the app's spelling choices.
extension ComposerTextView {
    /// The block marks of the text now.
    func blockMarks() -> ComposerBlockMarks {
        ComposerBlockMarks(lines: blockLines())
    }

    /// The text or a block changed: the marks are drawn again and VoiceOver hears of a new block at the caret.
    func blocksChanged() {
        syncCodeSpacing()
        marksValid = false
        needsDisplay = true
        speakCaretBlock()
    }

    /// A code block keeps room for its box's padding and Slack's margins: its first line takes the space above before its
    /// paragraph, its last line the space below after it, every other line none. At the text's ends, where TextKit drops
    /// paragraph spacing, the view keeps that room itself (`codeEnds`).
    func syncCodeSpacing() {
        let lines = blockMarks().lines
        let isCode = { (line: ComposerBlockLine?) in line?.paragraph?.block.isSameKind(as: .codeBlock(.unspecified)) == true }
        let ends: (top: CGFloat, bottom: CGFloat) = (
            isCode(lines.first) ? typography.codeMarginAbove + typography.codePadding : 0,
            isCode(lines.last) ? typography.codePadding + typography.codeMarginBelow : 0)
        if ends != codeEnds {
            codeEnds = ends
            invalidateTextContainerOrigin()
            needsLayout = true
        }
        guard let storage, storage.length > 0, !hasMarkedText() else {
            return
        }
        var changes: [(NSRange, NSParagraphStyle)] = []
        for (index, line) in lines.enumerated() {
            let range = NSRange(location: line.range.location, length: min(line.range.length + 1, storage.length - line.range.location))
            guard range.length > 0 else {
                continue
            }
            let code = isCode(line)
            let before = code && line.startsBlock && index > 0 ? typography.codeMarginAbove + typography.codePadding : 0
            let after = code && line.endsBlock && index + 1 < lines.count ? typography.codePadding + typography.codeMarginBelow : 0
            guard let style = storage.rulerAttributes(in: NSRange(location: range.location, length: 1))[.paragraphStyle] as? NSParagraphStyle,
                style.paragraphSpacingBefore != before || style.paragraphSpacing != after, let changed = style.mutableCopy() as? NSMutableParagraphStyle
            else {
                continue
            }
            changed.paragraphSpacingBefore = before
            changed.paragraphSpacing = after
            changes.append((range, changed))
        }
        guard !changes.isEmpty else {
            return
        }
        storage.beginEditing()
        for (range, style) in changes {
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        storage.endEditing()
    }

    /// The marks as they are drawn now, laid out afresh: what a test reads as drawn.
    package func currentMarks() -> [ComposerDrawnMark] {
        drawnMarks = ComposerMarkPainter.marks(of: self, blocks: blockMarks())
        marksValid = true
        marksWidth = bounds.width
        return drawnMarks
    }

    /// What VoiceOver says of the block at `location`: a list item's kind, level and place, a quote, a code block; nil
    /// for a plain line or a heading.
    package func blockDescription(at location: Int) -> String? {
        guard let line = blockMarks().line(at: location) else {
            return nil
        }
        switch line.paragraph?.block {
        case .bulletedItem, .numberedItem:
            guard let list = line.list else {
                return nil
            }
            let numbered = line.paragraph?.block.isSameKind(as: .numberedItem(.one)) == true
            if list.depth > 0 {
                return numbered
                    ? L10n.composerBlockNestedNumberedItem(level: list.depth + 1, position: list.position, count: list.count)
                    : L10n.composerBlockNestedBulletedItem(level: list.depth + 1, position: list.position, count: list.count)
            }
            return numbered
                ? L10n.composerBlockNumberedItem(position: list.position, count: list.count)
                : L10n.composerBlockBulletedItem(position: list.position, count: list.count)
        case .quote: return L10n.composerBlockQuote()
        case .codeBlock: return L10n.composerBlockCode()
        case .divider: return L10n.composerBlockDivider()
        case .heading, .none: return nil
        }
    }

    /// Tells VoiceOver of the caret's block when it changes: entering a list item says its place ("Numbered list, item
    /// 2 of 3"), a quote or code block says so, and leaving one for a plain line says "Plain text". Nothing is said
    /// while the caret stays in one block, while the box's own edit is under way (it speaks once when done, so a new
    /// list item is never first called plain text), or while VoiceOver does not run (nothing is even worked out then, so
    /// typing pays nothing for it).
    func speakCaretBlock() {
        guard case .textSystem = editSource, case .running = screenReader.state, selectedRange().length == 0, !hasMarkedText() else {
            return
        }
        let described = blockDescription(at: selectedRange().location)
        guard described != spokenBlock else {
            return
        }
        let left = spokenBlock != nil
        spokenBlock = described
        if let described {
            accessibilityPoster.announce(described, priority: .medium, from: self)
        } else if left {
            accessibilityPoster.announce(L10n.composerBlockPlain(), priority: .medium, from: self)
        }
    }

    /// The list attributes VoiceOver reads a line by (`AXListItemPrefix`, `AXListItemIndex`, `AXListItemLevel`, and
    /// `AXBlockQuoteLevel` for a quote), added to `text`, which holds `range` of the field.
    func addBlockAccessibility(to text: NSMutableAttributedString, for range: NSRange) {
        for line in blockMarks().lines {
            let span = NSIntersectionRange(line.range, range)
            guard span.length > 0 || (line.range.length == 0 && NSLocationInRange(line.range.location, range)) else {
                continue
            }
            let local = NSRange(location: span.location - range.location, length: span.length)
            guard local.location >= 0, NSMaxRange(local) <= text.length, local.length > 0 else {
                continue
            }
            if let list = line.list {
                text.addAttribute(NSAttributedString.Key("AXListItemPrefix"), value: ComposerNativeEditor.accessibilityListPrefix(list.marker), range: local)
                text.addAttribute(NSAttributedString.Key("AXListItemIndex"), value: NSNumber(value: list.position), range: local)
                text.addAttribute(NSAttributedString.Key("AXListItemLevel"), value: NSNumber(value: list.depth + 1), range: local)
            } else if case .quote = line.paragraph?.block {
                text.addAttribute(NSAttributedString.Key("AXBlockQuoteLevel"), value: NSNumber(value: 1), range: local)
            }
        }
    }

    /// The Format menu's items show the formats on at the selection as checked, as the bar shows them pressed; the
    /// Spelling and Grammar items show the app's choices; Smart Quotes and Smart Dashes are unavailable, since a message
    /// box never substitutes them (they corrupt code).
    func validateBlockMenuItem(_ item: NSMenuItem) -> Bool? {
        guard let action = item.action else {
            return nil
        }
        let formats: [Selector: ComposerFormat] = [
            #selector(toggleComposerBold(_:)): .bold, #selector(toggleComposerItalic(_:)): .italic, #selector(toggleComposerUnderline(_:)): .underline,
            #selector(toggleComposerStrikethrough(_:)): .strikethrough, #selector(toggleComposerInlineCode(_:)): .inlineCode,
            #selector(toggleComposerQuote(_:)): .quote, #selector(toggleComposerBulletedList(_:)): .bulletedList,
            #selector(toggleComposerNumberedList(_:)): .numberedList, #selector(toggleComposerCodeBlock(_:)): .codeBlock,
        ]
        if let format = formats[action] {
            item.state = formatsCoveringSelection().contains(format) ? .on : .off
            return isEditable && !hasMarkedText()
        }
        let choices = spelling.choices
        switch action {
        case #selector(toggleAutomaticSpellingCorrection(_:)), #selector(toggleAutomaticTextReplacement(_:)):
            item.state = choices.correctsAutomatically ? .on : .off
            return true
        case #selector(toggleContinuousSpellChecking(_:)):
            item.state = choices.underlinesMisspellings ? .on : .off
            return true
        case #selector(toggleGrammarChecking(_:)):
            item.state = choices.checksGrammar ? .on : .off
            return true
        case #selector(toggleAutomaticQuoteSubstitution(_:)), #selector(toggleAutomaticDashSubstitution(_:)):
            item.state = .off
            return false
        default:
            return nil
        }
    }

    /// Edit › Spelling and Grammar › Correct Spelling Automatically: the app's choice for every box, kept.
    override package func toggleAutomaticSpellingCorrection(_ sender: Any?) {
        spelling.choices.correctsAutomatically.toggle()
    }

    /// Edit › Substitutions › Text Replacement: one choice with automatic correction, since both change what was typed.
    override package func toggleAutomaticTextReplacement(_ sender: Any?) {
        spelling.choices.correctsAutomatically.toggle()
    }

    /// Edit › Spelling and Grammar › Check Spelling While Typing: the app's choice for every box, kept.
    override package func toggleContinuousSpellChecking(_ sender: Any?) {
        spelling.choices.underlinesMisspellings.toggle()
    }

    /// Edit › Spelling and Grammar › Check Grammar With Spelling: the app's choice for every box, kept.
    override package func toggleGrammarChecking(_ sender: Any?) {
        spelling.choices.checksGrammar.toggle()
    }

    /// Smart quotes stay off in a message box.
    override package func toggleAutomaticQuoteSubstitution(_ sender: Any?) {}

    /// Smart dashes stay off in a message box.
    override package func toggleAutomaticDashSubstitution(_ sender: Any?) {}
}
