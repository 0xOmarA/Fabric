/// Removal of legacy rich-reply fallbacks, once, before any surface sees a reply (ES 1.7.1, RENDER-05; spec
/// `rich_replies.md`, changed in v1.13).
///
/// In `body`, the leading lines that start with `> ` are removed, stopping at the first line without the
/// prefix, and the blank line that separated the fallback from the reply goes with them. In
/// `formatted_body`, the sanitiser removes every `mx-reply` element with its content, which covers the
/// leading one the spec names. Fabric never sends a fallback.
package enum ReplyFallback {
    /// The fallback prefix of a quoted line.
    private static let prefix = "> "

    /// `body` without its leading fallback lines.
    package static func strip(body: String) -> String {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false)[...]
        let quoted = lines.prefix { $0.hasPrefix(prefix) }.count
        guard quoted > 0 else {
            return body
        }
        lines = lines.dropFirst(quoted)
        if lines.first?.isEmpty == true {
            lines = lines.dropFirst()
        }
        return lines.joined(separator: "\n")
    }
}

/// Whether a message is a rich reply, which decides whether its plain body loses a leading fallback.
package enum ReplyRelation: Sendable, Hashable {
    /// `m.relates_to.m.in_reply_to` is present.
    case reply
    /// The message replies to nothing; a leading `> ` line is the sender's own quote.
    case standalone
}
