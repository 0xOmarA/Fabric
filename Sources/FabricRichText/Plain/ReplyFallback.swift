/// Removal of legacy rich-reply fallbacks, once, before any surface sees a reply (ES 1.7.1, RENDER-05; spec
/// `rich_replies.md`, changed in v1.13).
///
/// In `body`, the leading lines that start with `> ` are removed, stopping at the first line without the
/// prefix, and the blank line that separated the fallback from the reply goes with them. In
/// `formatted_body`, the sanitiser removes every `mx-reply` element with its content, which covers the
/// leading one the spec names; `strip(html:)` does the same for HTML that is sent on (Forward…). Fabric never
/// sends a fallback.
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

    /// `html` without its `mx-reply` elements, the HTML half of a legacy fallback, as the timeline shows it: the
    /// sanitiser removes every such element with its content wherever it sits and however it is written (any letter
    /// case, with attributes, after whitespace or other content, in a message that replies to nothing), since the
    /// tokenizer lower-cases names and the tree builder finds the element anywhere in the tree. When the tree holds one,
    /// the result is the sanitised document written back (`HTMLSerializer`), which parses to the document the timeline
    /// drew; `html` without one is left as it is.
    package static func strip(html: String) -> StrippedHTML {
        let nodes = TreeBuilder.build(html)
        guard nodes.contains(where: holdsReplyFallback) else {
            return .unchanged
        }
        let document = Sanitizer.document(from: nodes)
        return .stripped(document.blocks.isEmpty ? nil : HTMLSerializer.html(document))
    }

    /// Whether `node` is or holds an `mx-reply` element.
    private static func holdsReplyFallback(_ node: HTMLNode) -> Bool {
        guard case .element(let element) = node else {
            return false
        }
        if case .replyFallback = element.kind {
            return true
        }
        return element.children.contains(where: holdsReplyFallback)
    }
}

/// What removing the reply fallback from a formatted body left.
package enum StrippedHTML: Sendable, Equatable {
    /// The HTML holds no `mx-reply` element.
    case unchanged
    /// The HTML without its `mx-reply` elements; nil when nothing else was in it, so the body is all the message shows.
    case stripped(String?)
}

/// Whether a message is a rich reply, which decides whether its plain body loses a leading fallback.
package enum ReplyRelation: Sendable, Hashable {
    /// `m.relates_to.m.in_reply_to` is present.
    case reply
    /// The message replies to nothing; a leading `> ` line is the sender's own quote.
    case standalone
}
