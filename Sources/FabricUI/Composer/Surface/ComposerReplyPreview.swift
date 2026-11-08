package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricStrings

/// What the composer's reply row shows of the message replied to (DESIGN.md 3.11.8): "Replying to Ava Chen" over a
/// one-line quote, or "Photo", "Video" or the file's name for media, or the waiting state when the original is not
/// shown.
///
/// ```swift
/// let preview = ComposerReplyPreview(item: item) ?? .waiting
/// ```
nonisolated package struct ComposerReplyPreview: Sendable, Equatable {
    /// The sender's name as the transcript shows it, if known.
    package let sender: UserText?
    /// The one-line quote.
    package let quote: String

    /// A preview from its parts.
    package init(sender: UserText?, quote: String) {
        self.sender = sender
        self.quote = quote
    }

    /// The preview of a message the transcript does not show yet.
    package static let waiting = ComposerReplyPreview(sender: nil, quote: L10n.composerReplyWaiting())

    /// The preview of a transcript row, or `nil` for a row that is not a message.
    package init?(item: TimelineItem) {
        switch item.content {
        case .message(let message):
            self.init(
                sender: TimelineText.sender(message.header.senderLabel),
                quote: Self.oneLine(PlainProjection.text(of: message.document, for: .export, names: NoMentionNames()).revealForDisplay()))
        case .media(let media):
            let quote: String =
                switch media.kind {
                case .image, .sticker: L10n.composerReplyPhoto()
                case .video: L10n.composerReplyVideo()
                case .audio, .file: Self.oneLine(media.body.revealForDisplay())
                }
            self.init(sender: TimelineText.sender(media.header.senderLabel), quote: quote)
        case .outgoing, .location, .call, .verificationRequest, .poll, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable,
            .unsupported, .gap, .boundary, .daySeparator, .readMarker:
            return nil
        }
    }

    /// The first line of `text`.
    private static func oneLine(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).first ?? "")
    }
}
