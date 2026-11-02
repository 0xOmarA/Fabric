internal import FabricCore

/// Finds links and mentions in plain text: one linear left-to-right pass, no regular expressions, the same
/// answer on every macOS version (ES 1.7.4).
///
/// It recognises web URLs (`http://`, `https://`, and `www.` read as `https`), `mailto:` addresses, `matrix:`
/// URIs and matrix.to permalinks (as mentions), bare Matrix identifiers by the spec grammar (`@user:server`,
/// `#alias:server`, `!room:server`) and `@room`. A match starts at a word boundary; trailing `.,:;!?`, an
/// unbalanced closing bracket and an unbalanced `'` are trimmed off a URL. Callers never pass code.
///
/// ```swift
/// LinkScanner.inlines(in: "see https://example.org.")   // text "see ", link, text "."
/// ```
package enum LinkScanner {
    /// `text` split into text, links and mentions.
    package static func inlines(in text: String) -> [RichInline] {
        let found = matches(in: text)
        guard !found.isEmpty else {
            return text.isEmpty ? [] : [.text(text)]
        }
        var result: [RichInline] = []
        var cursor = text.startIndex
        for match in found {
            if cursor < match.range.lowerBound {
                result.append(.text(String(text[cursor..<match.range.lowerBound])))
            }
            let visible = [RichInline.text(String(text[match.range]))]
            switch match.kind {
            case .link(let url): result.append(.link(url, visible))
            case .mention(let target, let action): result.append(.mention(target, visible, action: action))
            }
            cursor = match.range.upperBound
        }
        if cursor < text.endIndex {
            result.append(.text(String(text[cursor...])))
        }
        return result
    }

    /// Every link and mention in `text`, in order and without overlaps.
    package static func matches(in text: String) -> [LinkMatch] {
        scan(text).matches
    }

    /// The matches of `text` with the number of scalars the scan read to find them (none when no byte of the text
    /// can start a match), so a test can show the scan stays linear on hostile text (C98).
    package static func scan(_ text: String) -> LinkScanOutcome {
        guard text.utf8.contains(where: Self.mayStartMatch) else {
            return LinkScanOutcome(matches: [], scalarReads: 0)
        }
        let scan = LinkScan(text)
        let matches = scan.run()
        return LinkScanOutcome(matches: matches, scalarReads: scan.reads.count)
    }

    /// The destination of `text` when the whole of it is one web or `mailto:` link.
    static func wholeTextLink(_ text: String) -> LinkDestination? {
        let found = matches(in: text)
        guard found.count == 1, let match = found.first, match.range == text.startIndex..<text.endIndex,
            case .link(let url) = match.kind
        else {
            return nil
        }
        return url.destination
    }

    /// Bytes without which no match is possible: every URL has `:` or `.`, every identifier a sigil.
    private static func mayStartMatch(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: ":") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "@")
            || byte == UInt8(ascii: "#") || byte == UInt8(ascii: "!")
    }
}

/// What one scan found and the work it did.
package struct LinkScanOutcome: Sendable, Hashable {
    /// Every link and mention, in order and without overlaps.
    package let matches: [LinkMatch]
    /// The scalars the scan read, each rule's reads counted.
    package let scalarReads: Int
}

/// One link or mention the scanner found.
package struct LinkMatch: Sendable, Hashable {
    /// Where the visible text is in the scanned string.
    package let range: Range<String.Index>
    /// What the text links to.
    package let kind: LinkMatchKind
}

/// What a scanned span links to.
package enum LinkMatchKind: Sendable, Hashable {
    /// A web or `mailto:` link.
    case link(LinkURL)
    /// A user, room or event, or `@room`, with the action a `matrix:` URI asked for where it applies (`MatrixLink`).
    case mention(MentionTarget, action: MatrixURIAction? = nil)
}


/// The word characters link detection and shortcut boundaries agree on.
enum ScalarClass {
    /// A letter or digit: ASCII, or a non-ASCII alphabetic or numeric scalar.
    static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else {
            return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        }
        return HTMLBytes.isASCIIAlphanumeric(UInt8(scalar.value))
    }
}
