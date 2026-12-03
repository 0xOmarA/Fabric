internal import FabricCore

/// Applies a text correction to the received tree while retaining wrappers the composer cannot author.
/// Offsets are in the editor's source projection. Word changes may belong to different runs;
/// structural changes are handled by the native editor.
package enum RichTextCorrection {
    /// Each correction belongs to its original run. The complete result must project to the edited text.
    package static func applying(to source: RichDocument, edited: String) -> RichDocument? {
        let old = VisibleText.of(source)
        guard old != edited else { return nil }
        func applying(_ changes: [TextChange]) -> RichDocument? {
            var edit = LeafEdit(changes: changes[...], totalLength: old.utf16.count)
            let result = RichDocument(blocks: edit.blocks(source.blocks))
            return edit.changes.isEmpty && VisibleText.of(result) == edited ? result : nil
        }
        // Keep word replacements anchored inside the original word, including insertions at the
        // beginning or end of a concealed word beside an ordinary run.
        let oldWords = old.split(whereSeparator: \.isWhitespace)
        let newWords = edited.split(whereSeparator: \.isWhitespace)
        if oldWords.count == newWords.count {
            var changes: [TextChange] = []
            var end = old.startIndex
            var position = 0
            for (original, updated) in zip(oldWords, newWords) {
                position += old[end..<original.startIndex].utf16.count
                let length = original.utf16.count
                if original != updated {
                    changes.append(TextChange(location: position, removed: length, inserted: String(updated)))
                }
                position += length
                end = original.endIndex
            }
            if !changes.isEmpty, let result = applying(changes) { return result }
        }
        let prefixCount = zip(old, edited).prefix(while: ==).count
        let before = old.dropFirst(prefixCount)
        let after = edited.dropFirst(prefixCount)
        let suffix = zip(before.reversed(), after.reversed()).prefix(while: ==).count
        return applying([TextChange(location: old.prefix(prefixCount).utf16.count,
                                    removed: before.dropLast(suffix).utf16.count, inserted: String(after.dropLast(suffix)))])
    }
}

/// One change in the original visible text.
private struct TextChange {
    /// UTF-16 offset in the original message.
    let location: Int
    /// UTF-16 units replaced.
    let removed: Int
    /// Replacement text in the editor.
    let inserted: String
}

/// Walks the source lines in the same reading order as VisibleText. Captions, presentation fallbacks,
/// mention labels and image identities belong to their original elements.
private struct LeafEdit {
    /// Changes still to apply, from the start of the original to its end.
    var changes: ArraySlice<TextChange>
    /// Extent of the source projection.
    let totalLength: Int
    /// UTF-16 units consumed in the original.
    var position = 0
    /// Whether the current sequence already emitted a line.
    var hasLine = false

    /// Starts a projected line. Newlines between blocks and spaces between blocks in a table cell both occupy one unit.
    mutating func line() {
        if hasLine { position += 1 }
        hasLine = true
    }

    /// Replaces the selected portion of a single text leaf, preserving whole Unicode characters.
    mutating func text(_ original: UserText) -> UserText {
        let value = original.revealForDisplay()
        let count = value.utf16.count
        defer { position += count }
        var previous = value.startIndex
        var previousOffset = 0
        var result = ""
        var changed = false
        while let next = changes.first {
            let start = next.location - position
            guard start >= 0, start + next.removed <= count else { break }
            if next.removed == 0, (start == 0 && position > 0 || start == count && position + count < totalLength) {
                // The editor cannot distinguish the two sides of an opaque formatting boundary.
                break
            }
            let units = value.utf16
            let first = units.index(previous, offsetBy: start - previousOffset)
            let last = units.index(first, offsetBy: next.removed)
            guard let a = String.Index(first, within: value), let b = String.Index(last, within: value) else { break }
            result += value[previous..<a] + next.inserted
            previous = b
            previousOffset = start + next.removed
            changes = changes.dropFirst()
            changed = true
        }
        return changed ? UserText(result + value[previous...]) : original
    }

    /// Rebuilds blocks around the changed leaf, retaining invisible elements and all unchanged attributes.
    mutating func blocks(_ original: [RichBlock]) -> [RichBlock] {
        original.map { block in
            switch block {
            case .paragraph(let content):
                line()
                return .paragraph(inlines(content))
            case .heading(let level, let content):
                line()
                return .heading(level, inlines(content))
            case .quote(let inner): return .quote(blocks(inner))
            case .list(let style, let items): return .list(style, items: items.map { blocks($0) })
            case .codeBlock(let language, let code):
                line()
                return .codeBlock(language, text(code))
            case .details(let summary, let body):
                line()
                return .details(summary: inlines(summary), body: blocks(body))
            case .table(let table):
                return .table(RichTable(caption: table.caption, header: rows(table.header), body: rows(table.body)))
            case .maths(let source, _):
                line()
                position += source.revealForDisplay().utf16.count
                return block
            case .rule: return block
            }
        }
    }

    /// Each table row is a line, with tab-separated cells.
    mutating func rows(_ original: [RichTableRow]) -> [RichTableRow] {
        original.map { row in
            line()
            let cells = row.cells.enumerated().map { index, cell in
                if index > 0 { position += 1 }
                hasLine = false
                return RichTableCell(role: cell.role, content: blocks(cell.content))
            }
            hasLine = true
            return RichTableRow(cells: cells)
        }
    }

    /// Only plain text is editable inside its original wrapper. Opaque inline content advances the cursor.
    mutating func inlines(_ original: [RichInline]) -> [RichInline] {
        original.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let value):
                let replacement = text(value)
                guard replacement != value else { return [inline] }
                return replacement.revealForDisplay().split(separator: "\n", omittingEmptySubsequences: false)
                    .enumerated().flatMap { index, line in
                        let words: [RichInline] = line.isEmpty ? [] : [.text(String(line))]
                        return index == 0 ? words : [.lineBreak] + words
                    }
            case .styled(let style, let children): return [.styled(style, inlines(children))]
            case .link(let target, let children): return [.link(target.url, inlines(children))]
            case .colored(let colors, let children): return [.colored(colors, inlines(children))]
            case .spoiler(let reason, let children): return [.spoiler(reason, inlines(children))]
            case .mention, .inlineImage, .maths, .lineBreak:
                position += VisibleText.of([inline]).utf16.count
                return [inline]
            }
        }
    }
}
