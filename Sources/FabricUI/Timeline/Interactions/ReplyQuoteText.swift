package import FabricPresentation
package import FabricCore
internal import Foundation
internal import FabricStrings

/// The words of a rich reply's context and one-line quote (DESIGN.md C52): "replied to Ava Chen" in the name row, and
/// the original's first line, its kind, or the sentence of the state it is in. The quote is never blank and never
/// shows text the original's own row hides.
nonisolated package struct ReplyQuoteText: Sendable, Equatable {
    /// The original's sender as the context names them, or nil when the context names no one ("replied to a message").
    package let name: UserText?
    /// The quote's line.
    package let line: String
    /// How the line is set.
    package let style: ReplyQuoteStyle
    /// The symbol before the line, for a state that has one.
    package let symbol: SymbolName?

    /// The words of `quote` in `context`.
    package static func of(_ quote: ReplyQuote, context: TimelineRowContext) -> ReplyQuoteText {
        switch quote.target {
        case .missing:
            return ReplyQuoteText(name: nil, line: L10n.actionsQuoteNotLoaded(), style: .state, symbol: nil)
        case .notShown:
            return ReplyQuoteText(name: nil, line: L10n.actionsQuoteMessage(), style: .plain, symbol: nil)
        case .shown(let content):
            let header = TimelineRowHeader.header(of: content)
            let name = header.map { TimelineText.sender($0.senderLabel) }
            switch content {
            case .redacted:
                return ReplyQuoteText(name: name, line: L10n.actionsQuoteRemoved(), style: .state, symbol: .trash)
            case .awaitingDecryption:
                return ReplyQuoteText(name: name, line: L10n.actionsQuoteWaiting(), style: .state, symbol: .fabricShieldDotted)
            case .undecryptable:
                return ReplyQuoteText(name: name, line: TimelineText.summary(of: content, context: context), style: .state, symbol: .xmarkShield)
            case .message(let message) where message.header.disclosure == .collapsedUnverifiedDevice:
                let sender = name ?? UserText("")
                return ReplyQuoteText(name: name, line: L10n.actionsQuoteUnverified(name: sender), style: .state, symbol: nil)
            default:
                let summary = TimelineText.summary(of: content, context: context)
                let first = summary.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                let line = first.trimmingCharacters(in: .whitespaces).isEmpty ? L10n.actionsQuoteMessage() : first
                return ReplyQuoteText(name: name, line: line, style: .plain, symbol: nil)
            }
        }
    }

    /// The context's words: "replied to Ava Chen", or "replied to a message" when no one is named.
    package var context: String {
        guard let name else {
            return L10n.actionsRepliedToMessage()
        }
        return L10n.actionsRepliedTo(name: name)
    }
}

/// How a quote's line is set.
nonisolated package enum ReplyQuoteStyle: Sendable, Hashable {
    /// The original's own words or kind.
    case plain
    /// A state of the original (waiting, removed, not loaded, hidden), in italic.
    case state
}
