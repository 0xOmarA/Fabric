internal import FabricPush

/// Glob-style matching as the Matrix appendices define it, for server ACLs and moderation policy rules: `*` matches
/// any run of characters (including none), `?` matches exactly one character, every other character matches itself,
/// and case does not matter.
///
/// This is the entry point for FabricSync and the modules above it that do not depend on FabricPush; the matching
/// is FabricPush's `GlobPattern`, the one matcher of push rules too, which works on characters (so `?` takes one
/// character of a non-ASCII name, never one of its UTF-8 bytes) and never backtracks.
///
/// ```swift
/// GlobPattern.matches("*.example.org", "chat.example.org")   // true
/// GlobPattern.matches("?.example.org", "ü.example.org")      // true
/// ```
package enum GlobPattern {
    /// Whether the whole of `text` matches `pattern`.
    package static func matches(_ pattern: String, _ text: String) -> Bool {
        FabricPush.GlobPattern(pattern).matches(text, mode: .wholeValue)
    }
}
