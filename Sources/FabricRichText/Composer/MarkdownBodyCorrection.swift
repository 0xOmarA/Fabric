/// Keeps Markdown delimiters, link destinations and blank lines in another client's plain body.
/// The caller reparses the result and compares the entire rich message before using it.
enum MarkdownBodyCorrection {
    /// Carries word changes from the two projections into the corresponding original lines.
    static func update(_ source: String, from before: String, to after: String) -> String? {
        let raw = source.split(separator: "\n", omittingEmptySubsequences: false)
        let old = before.split(separator: "\n", omittingEmptySubsequences: false)
        let new = after.split(separator: "\n", omittingEmptySubsequences: false)
        guard raw.count == old.count, old.count == new.count else { return nil }
        var result: [String] = []
        for index in raw.indices {
            if old[index] == new[index] {
                result.append(String(raw[index]))
            } else if raw[index] == old[index] {
                result.append(String(new[index]))
            } else if let updated = correct(raw[index], from: old[index], to: new[index]) {
                result.append(updated)
            } else {
                return nil
            }
        }
        return result.joined(separator: "\n")
    }

    /// Include unchanged letters in the edited word to distinguish repeated short substrings.
    private static func correct(_ raw: Substring, from old: Substring, to new: Substring) -> String? {
        let prefix = zip(old, new).prefix(while: ==).count
        let common = old.prefix(prefix)
        let start = common.lastIndex(where: \.isWhitespace).map { common.index(after: $0) } ?? common.startIndex
        let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix(while: ==).count
        let tail = old.suffix(suffix)
        let end = tail.firstIndex(where: \.isWhitespace) ?? tail.endIndex
        let original = old[start..<end]
        guard !original.isEmpty, let hit = raw.firstRange(of: original),
            raw[hit.upperBound...].firstRange(of: original) == nil else { return nil }
        let replacement = new.dropFirst(old[..<start].count).dropLast(old[end...].count)
        return String(raw[..<hit.lowerBound]) + replacement + raw[hit.upperBound...]
    }
}
