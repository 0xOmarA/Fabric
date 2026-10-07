/// Glob-style matching as the Matrix appendices define it, used by server ACLs and moderation policy rules: `*`
/// matches any run of characters (including none), `?` matches exactly one, every other character matches
/// itself, and ASCII case does not matter because the names it is used on (server names, user IDs' servers) do
/// not distinguish it.
///
/// The match is iterative with one backtrack point, so a hostile pattern such as `*a*a*a*a*b` costs at most the
/// product of the two lengths and never an exponential search.
///
/// ```swift
/// GlobPattern.matches("*.example.org", "chat.example.org")   // true
/// ```
package enum GlobPattern {
    /// Whether the whole of `text` matches `pattern`.
    package static func matches(_ pattern: String, _ text: String) -> Bool {
        let pattern = Array(pattern.lowercased().utf8)
        let text = Array(text.lowercased().utf8)
        var patternIndex = 0
        var textIndex = 0
        var resume: Backtrack?
        while textIndex < text.count {
            if patternIndex < pattern.count, pattern[patternIndex] == UInt8(ascii: "*") {
                resume = Backtrack(pattern: patternIndex + 1, text: textIndex)
                patternIndex += 1
            } else if patternIndex < pattern.count, pattern[patternIndex] == UInt8(ascii: "?") || pattern[patternIndex] == text[textIndex] {
                patternIndex += 1
                textIndex += 1
            } else if let back = resume {
                resume = Backtrack(pattern: back.pattern, text: back.text + 1)
                patternIndex = back.pattern
                textIndex = back.text + 1
            } else {
                return false
            }
        }
        while patternIndex < pattern.count, pattern[patternIndex] == UInt8(ascii: "*") {
            patternIndex += 1
        }
        return patternIndex == pattern.count
    }
}

/// Where a match resumes after the last `*` swallowed one more character.
private struct Backtrack {
    /// The pattern position after the `*`.
    let pattern: Int
    /// The text position the `*` has consumed up to.
    let text: Int
}
