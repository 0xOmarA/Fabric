package import AppKit
internal import FabricRichText
internal import FabricCore

/// Copy and paste (ES 1.8.6 rules 5 and 7, ES 1.7.7, DESKTOP-07).
///
/// Copying writes Fabric's private type (the selection's HTML, which keeps pills as mentions), HTML for other
/// applications, and plain text in which each pill is its display text, which is also what Services receive.
/// Pasting reads the richest supported type: files and images become attachment chips, Fabric's own type and HTML
/// go through the sanitiser off the main actor, RTF is mapped onto the composer's subset, and plain text is pasted
/// literally unless it is larger than 64 KiB, which offers "Send as file?" instead.
extension ComposerTextView {
    /// What the composer writes when copying or serving a selection.
    override package var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.composerDocument, .html, .string]
    }

    /// What the composer accepts.
    override package var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.composerDocument, .html, .rtf, .string, .fileURL, .png, .tiff]
    }

    /// Writes the selection as one type.
    override package func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let selected = attributedString().attributedSubstring(from: selectedRange())
        switch type {
        case .composerDocument, .html:
            let draft = ComposerSerializer.document(from: selected)
            let document = type == .html ? MessageParagraphs.forDisplay(draft) : draft
            return pboard.setString(HTMLSerializer.html(document), forType: type)
        case .string:
            return pboard.setString(Self.plainText(of: selected), forType: .string)
        default:
            return super.writeSelection(to: pboard, type: type)
        }
    }

    /// Pastes the richest supported type.
    override package func paste(_ sender: Any?) {
        if holds({ $0.paste(sender) }) { return }
        guard isEditable, !hasMarkedText() else { return }
        let board = pasteboardForReading()
        paste(ComposerPasteboard.content(of: board), changeCount: board.changeCount)
    }

    /// Paste and Match Style: the plain text, literally.
    override package func pasteAsPlainText(_ sender: Any?) {
        if holds({ $0.pasteAsPlainText(sender) }) { return }
        guard isEditable, !hasMarkedText(), let text = pasteboardForReading().string(forType: .string) else {
            return
        }
        pasteText(text, linkingSelection: false)
    }

    /// Rich paste is the composer's ordinary paste.
    override package func pasteAsRichText(_ sender: Any?) {
        paste(sender)
    }

    /// Paste as Formatted Markdown (Edit menu): the plain text typed through the shortcut subset, inserted visibly
    /// so the user sees the result before sending.
    @objc package func pasteAsFormattedMarkdown(_ sender: Any?) {
        if holds({ $0.pasteAsFormattedMarkdown(sender) }) { return }
        guard isEditable, !hasMarkedText(), let text = pasteboardForReading().string(forType: .string) else {
            return
        }
        let caret = selectedRange().location
        let startsParagraph = paragraphRange(at: caret).location == caret
        insert(MarkdownShortcuts.document(typing: text, settings: .standard, startsParagraph: startsParagraph))
    }

    /// Enables paste when the same pasteboard the action reads has a supported type.
    func validatePaste(_ action: Selector) -> Bool? {
        switch action {
        case #selector(paste(_:)), #selector(pasteAsRichText(_:)):
            let available = pasteboardForReading().types ?? []
            let supported: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .composerDocument, .html, .rtf, .string, .png, .tiff]
            return isEditable && supported.contains { available.contains($0) }
        case #selector(pasteAsPlainText(_:)), #selector(pasteAsFormattedMarkdown(_:)):
            return isEditable && pasteboardForReading().types?.contains(.string) == true
        default: return nil
        }
    }

    /// Pastes `content` read from a pasteboard whose contents have `changeCount`.
    package func paste(_ content: PasteContent, changeCount: Int) {
        guard isEditable, !hasMarkedText() else {
            return
        }
        switch content {
        case .attachments(let attachments):
            actions?.composer(self, didPasteAttachments: attachments, changeCount: changeCount)
        case .html(let html, let spacing):
            if pastingIntoCode, case .paragraphs(let plain?) = spacing {
                pasteText(plain, linkingSelection: false)
            } else {
                actions?.composer(self, needsParsing: html, spacing: spacing)
            }
        case .rtf(let rtf):
            insert(ComposerSerializer.document(from: Self.attributedText(rtf: rtf)))
        case .plain(let text):
            pasteText(text, linkingSelection: true)
        case .nothing:
            break
        }
    }

    var pastingIntoCode: Bool {
        if case .codeBlock = replacementParagraph?.block { return true }
        return selectionFormatting.styles.contains(.code)
    }

    /// Inserts a plain paste or offers a large one as a file. Ordinary Paste can link selected text.
    private func pasteText(_ text: String, linkingSelection: Bool) {
        let selection = selectedRange()
        if text.utf8.count > ComposerLimits.pasteAsFileThreshold {
            actions?.composer(self, offersToSendAsFile: text)
        } else if linkingSelection, selection.length > 0, !pastingIntoCode, let url = try? LinkURL(text) {
            applyLink(url, to: selection)
        } else if linkingSelection, selection.length == 0, let chip = typography.messageChip(text),
                  !pastingIntoCode, selectionFormatting.styles.isEmpty, link(containing: selection) == nil {
            pasteRun(typography.attachmentText(chip, in: replacementParagraph), over: selection)
        } else if linkingSelection, let document = pastedMarkdown(text, at: selection) {
            let end = NSMaxRange(selection)
            let hasSuffix = end < NSMaxRange(paragraphRange(at: end))
            insert(document, preservingFinalBreak: hasSuffix && text.last?.isNewline == true)
        } else {
            var format = InlineFormat(styles: selectionFormatting.styles, link: nil)
            if let storage, let address = link(containing: selection), selection != address.range {
                format.followsAddress = ComposerRuns.runs(of: storage, in: address.range).first?.format.followsAddress == true
            }
            pasteRun(typography.text(text, format: format, in: replacementParagraph), over: selection)
        }
    }

    private func pasteRun(_ inserted: NSAttributedString, over selection: NSRange) {
        asUserEdit {
            replace(selection, with: inserted, restoring: selection)
            setSelectedRange(NSRange(location: selection.location + inserted.length, length: 0))
        }
    }

    /// Plain text read as Markdown, as Slack reads a paste, when it lands in plain prose; quotes, lists and code keep it as typed.
    private func pastedMarkdown(_ text: String, at selection: NSRange) -> RichDocument? {
        guard replacementParagraph == nil, !formatsCoveringSelection().contains(.inlineCode) else {
            return nil
        }
        let startsParagraph = paragraphRange(at: selection.location).location == selection.location
        // A complete pasted list, quote or fence needs its opening marker even
        // when the insertion point follows prose. Keep single-line markers literal.
        if !startsParagraph, text.dropLast().contains(where: \.isNewline),
           let fragment = MarkdownShortcuts.document(pasting: text, settings: shortcutSettings) {
            switch fragment.blocks.first {
            case .list, .quote, .codeBlock: return withSlackMarkup(fragment)
            default: break
            }
        }
        if let markdown = MarkdownShortcuts.document(pasting: text, settings: shortcutSettings, startsParagraph: startsParagraph) {
            return withSlackMarkup(markdown)
        }
        guard case .enabled = shortcutSettings.formatAsYouType, text.contains(where: { ":~`>".contains($0) }),
              startsParagraph || !text.hasPrefix(">") else { return nil }
        let lines: [[RichInline]] = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
            $0.isEmpty ? [] : [.text(UserText(String($0)))]
        }
        let literal = RichDocument(blocks: [.paragraph(Array(lines.joined(separator: [.lineBreak])))])
        let formatted = withSlackMarkup(literal)
        return formatted == literal ? nil : formatted
    }

    /// RTF as attributed text, read by a scratch text object: the text system's RTF reader is the only one without
    /// an out-pointer for document attributes.
    static func attributedText(rtf: Data) -> NSAttributedString {
        let reader = NSTextView(frame: .zero)
        reader.isRichText = true
        reader.replaceCharacters(in: NSRange(location: 0, length: 0), withRTF: rtf)
        return reader.attributedString()
    }

    /// The plain text of composer text: each pill is its display text, each custom emote its `:shortcode:`.
    static func plainText(of text: NSAttributedString) -> String {
        var plain = ""
        for run in ComposerRuns.runs(of: text) {
            switch run.attachment {
            case .none: plain += run.text
            case .pill(let pill): plain += String(repeating: pill.displayText, count: run.range.length)
            case .emote(let emote): plain += String(repeating: emote.plainText, count: run.range.length)
            case .linkChip(let url): plain += String(repeating: url.rawValue, count: run.range.length)
            case .other: break
            }
        }
        return plain
    }
}

/// Fabric's private pasteboard type: the HTML of a composer selection, read back with its pills.
extension NSPasteboard.PasteboardType {
    /// `app.fabric.composer.document`.
    package static let composerDocument = NSPasteboard.PasteboardType("app.fabric.composer.document")
}

/// What a paste carries, richest first.
nonisolated package enum PasteContent: Equatable {
    /// Files or images, which become attachment chips.
    case attachments([ComposerAttachment])
    /// HTML (Fabric's own copy or another application's), sanitised before insertion.
    case html(String, spacing: PastedLineSpacing = .paragraphs(plain: nil))
    /// RTF, mapped onto the composer's subset.
    case rtf(Data)
    /// Plain text, pasted literally.
    case plain(String)
    /// Nothing the composer reads.
    case nothing
}

/// Fabric's private clipboard format stores editor lines directly. Other HTML uses paragraph
/// boundaries and may also supply the original plain text.
nonisolated package enum PastedLineSpacing: Sendable, Equatable {
    /// Fabric's private pasteboard payload already includes every editor line.
    case composer
    /// External paragraph markup, optionally accompanied by a plain-text representation.
    case paragraphs(plain: String?)
}

/// Reading a pasteboard's richest supported content.
package enum ComposerPasteboard {
    /// The richest content of `pasteboard`: files, then images without text, then Fabric's type, HTML, RTF, text.
    package static func content(of pasteboard: NSPasteboard) -> PasteContent {
        // A folder cannot be sent as a file (a drop leaves folders out too), so it never becomes a chip.
        let files = ((pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }
        if !files.isEmpty {
            return .attachments(files.map(ComposerAttachment.file))
        }
        let types = pasteboard.types ?? []
        if !types.contains(.string), let image = image(on: pasteboard, types: types) {
            return .attachments([image])
        }
        if let url = pasteboard.string(forType: .URL), (try? LinkURL(url)) != nil {
            let plain = pasteboard.string(forType: .string)
            if plain == nil || plain == url { return .plain(url) }
        }
        if let html = pasteboard.string(forType: .composerDocument) {
            return .html(html, spacing: .composer)
        }
        if let html = pasteboard.string(forType: .html) {
            return .html(html, spacing: .paragraphs(plain: pasteboard.string(forType: .string)))
        }
        if let rtf = pasteboard.data(forType: .rtf) {
            return .rtf(rtf)
        }
        return pasteboard.string(forType: .string).map(PasteContent.plain) ?? .nothing
    }

    /// Image data on the pasteboard, PNG preferred.
    static func image(on pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> ComposerAttachment? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] where types.contains(type) {
            if let data = pasteboard.data(forType: type) {
                return .image(data, typeIdentifier: type.rawValue)
            }
        }
        return nil
    }
}
