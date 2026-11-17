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
    /// Whether a click on the context or the quote, and VoiceOver's Show Original, lead to the original: never for a
    /// reply to someone the account blocked (DESIGN.md 3.9).
    package let opensOriginal: Bool

    /// Words from their parts.
    init(name: UserText?, line: String, style: ReplyQuoteStyle, symbol: SymbolName?, opensOriginal: Bool = true) {
        self.name = name
        self.line = line
        self.style = style
        self.symbol = symbol
        self.opensOriginal = opensOriginal
    }

    /// The words of `quote` in `context`.
    package static func of(_ quote: ReplyQuote, context: TimelineRowContext) -> ReplyQuoteText {
        switch quote.target {
        case .blocked:
            return ReplyQuoteText(name: nil, line: L10n.actionsQuoteBlocked(), style: .state, symbol: nil, opensOriginal: false)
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
            case .undecryptable(_, let reason) where UndecryptableText.showing(reason) == .waiting:
                // A key that may still come: the quote waits as the message's own row does.
                return ReplyQuoteText(name: name, line: L10n.actionsQuoteWaiting(), style: .state, symbol: .fabricShieldDotted)
            case .undecryptable:
                return ReplyQuoteText(name: name, line: TimelineText.summary(of: content, context: context), style: .state, symbol: .xmarkShield)
            case _ where Self.fromUnverifiedDevice(content):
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

    /// Whether `content` came from a device its sender has not cross-signed: a quote never shows what its row hides
    /// (`UnverifiedDeviceHold`), whether a message, media, a location or a poll, collapsed or not.
    private static func fromUnverifiedDevice(_ content: TimelineItemContent) -> Bool {
        if case .fromUnverifiedDevice = content {
            return true
        }
        return UnverifiedDeviceHold.heldHeader(of: content) != nil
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
