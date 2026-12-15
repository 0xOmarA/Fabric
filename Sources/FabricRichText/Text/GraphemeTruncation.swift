/// Truncation that never splits a grapheme cluster: an emoji sequence, a flag or a letter with combining
/// marks stays whole (RENDER-08).
package enum GraphemeTruncation {
    /// The ellipsis that ends a truncated text.
    package static let ellipsis: Character = "\u{2026}"

    /// `text` when it has at most `limit` grapheme clusters, otherwise its first `limit - 1` clusters and an
    /// ellipsis, so the result has exactly `limit`. A limit below one yields an empty string.
    package static func truncate(_ text: String, to limit: Int) -> String {
        guard limit > 0 else {
            return ""
        }
        // The byte count cheaply bounds the number of clusters in a short preview.
        if text.utf8.count <= limit { return text }
        let cut = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        guard cut < text.endIndex else {
            return text
        }
        return String(text[..<text.index(before: cut)]) + String(ellipsis)
    }
}
