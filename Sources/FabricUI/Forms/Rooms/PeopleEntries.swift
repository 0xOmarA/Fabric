/// Splits what a person typed or pasted into a people field into entries (DESIGN.md 3.17.1): commas and line breaks
/// separate entries; inside one, each word that starts with `@` is an entry of its own (a Matrix ID holds no spaces),
/// and the words between them stay together, so a typed name such as "Alice Chen" is one entry, never two.
///
/// ```swift
/// PeopleEntries.split("@ava:example.org Alice Chen, @bob:example.org")   // ["@ava:example.org", "Alice Chen", "@bob:example.org"]
/// ```
nonisolated package enum PeopleEntries {
    /// The entries of `text`, in order, without empty ones.
    package static func split(_ text: String) -> [String] {
        var entries: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isNewline }) {
            var words: [Substring] = []
            for word in part.split(whereSeparator: \.isWhitespace) {
                if word.hasPrefix("@") {
                    if !words.isEmpty {
                        entries.append(words.joined(separator: " "))
                        words = []
                    }
                    entries.append(String(word))
                } else {
                    words.append(word)
                }
            }
            if !words.isEmpty {
                entries.append(words.joined(separator: " "))
            }
        }
        return entries
    }
}
