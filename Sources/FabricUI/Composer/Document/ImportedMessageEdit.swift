internal import AppKit
internal import FabricRichText

/// The received source for an edit which is richer than NSTextView's representation. Built only
/// on edit entry; typing never reserializes the message. Saving preserves untouched source blocks.
struct ImportedMessageEdit {
    /// The original blocks with the author's paragraph gaps restored.
    private let original: RichDocument
    /// The text and formatting presented to the native editor, by source block.
    private let groups: [[ComposerLine]]
    /// Used to compare the projected candidate with the actual edited attributes.
    private let writer: ComposerDocumentWriter

    /// Native editing needs no extra state if projecting the source preserves its outgoing structure.
    init?(original: RichDocument, baseline: RichDocument, typography: ComposerTypography) {
        guard MessageParagraphs.forDisplay(original) != MessageParagraphs.forDisplay(baseline) else { return nil }
        self.original = original
        let writer = ComposerDocumentWriter(typography: typography)
        self.writer = writer
        var lines = ComposerLineReader.lines(of: writer.write(original))[...]
        groups = original.blocks.map { block in
            let group = lines.prefix(writer.lineCount(of: block))
            lines = lines.dropFirst(group.count)
            return Array(group)
        }
    }

    /// Uses the source on either side of an edit and reconstructs only the changed blocks. Rereading the
    /// candidate must reproduce every line and every editable attribute, including deliberate format changes.
    func revision(_ storage: NSAttributedString, as edited: RichDocument) -> RichDocument? {
        var lines = ComposerLineReader.lines(of: storage)[...]
        var bounds = original.blocks.indices[...]
        while let first = bounds.first, lines.starts(with: groups[first]) {
            lines = lines.dropFirst(groups[first].count)
            bounds = bounds.dropFirst()
        }
        while let last = bounds.last, lines.suffix(groups[last].count).elementsEqual(groups[last]) {
            lines = lines.dropLast(groups[last].count)
            bounds = bounds.dropLast()
        }
        // Empty groups are invisible structures such as horizontal rules. They stay on their
        // original side of the change even when the neighbouring visible text is removed.
        let start = bounds.startIndex
        let end = bounds.endIndex
        let middle = RichDocument(blocks: Array(original.blocks[start..<end]))
        let native = RichDocument(blocks: ComposerLineGrouping.blocks(of: Array(lines), trimmingEnds: false))
        var replacement = native.blocks
        if !lines.isEmpty, !bounds.isEmpty {
            let previous = groups[start..<end].flatMap { $0 }
            let baseline = RichDocument(blocks: ComposerLineGrouping.blocks(of: previous, trimmingEnds: false))
            if MessageParagraphs.forDisplay(middle) != MessageParagraphs.forDisplay(baseline) {
                guard let corrected = RichTextCorrection.applying(to: middle, edited: VisibleText.of(native)) else { return nil }
                replacement = corrected.blocks
            }
        }
        let candidate = RichDocument(blocks: original.blocks[..<start] + replacement + original.blocks[end...])
        return ComposerSerializer.document(from: writer.write(candidate)) == edited ? candidate : nil
    }
}
