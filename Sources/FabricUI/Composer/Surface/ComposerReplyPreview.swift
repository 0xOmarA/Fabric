package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricStrings
internal import FabricSync

/// What the composer's reply row shows of the message replied to (DESIGN.md 3.11.8): "Replying to Ava Chen" over a
/// one-line quote in the preview projection the conversation list uses (a spoiler stays hidden behind its word, and no
/// Markdown markers such as a code fence, "> " or "- " are written), or "Photo", "Video" or the file's name for media, "Location", "Poll: <question>", the transcript's
/// words for a message it can't show ("Message deleted", "Waiting for this message", "Unable to decrypt"), or the waiting state when
/// the original is not shown.
nonisolated package struct ComposerReplyPreview: Sendable, Equatable {
    /// The sender's name as the transcript shows it, if known.
    package let sender: UserText?
    /// The one-line quote.
    package let quote: String
    /// Already loaded pixels from the original's timeline tile.
    package let thumbnail: CGImage?
    /// The original was removed, so its preview has a removal symbol.
    package let isRemoved: Bool

    package init(sender: UserText?, quote: String, thumbnail: CGImage? = nil, isRemoved: Bool = false) {
        self.sender = sender
        self.quote = quote
        self.thumbnail = thumbnail
        self.isRemoved = isRemoved
    }

    /// The preview of a message the transcript does not show yet.
    package static let waiting = ComposerReplyPreview(sender: nil, quote: L10n.composerReplyWaiting())

    /// The preview of a transcript row, or `nil` for a row that is not a message.
    package init?(item: TimelineItem, thumbnail: CGImage? = nil, names: any MentionNameLookup = NoMentionNames()) {
        self.init(content: item.content, thumbnail: thumbnail, names: names)
    }

    /// A stored thread parent, with the same treatment of spoilers, files and trust as a live reply.
    package init?(content: TimelineItemContent, thumbnail: CGImage? = nil, names: any MentionNameLookup = NoMentionNames()) {
        switch content {
        case .message(let message):
            self.init(
                sender: TimelineText.sender(message.header.senderLabel),
                quote: Self.oneLine(PlainProjection.text(of: message.document, for: .preview(Self.words), names: names).revealForDisplay()))
        case .media(let media):
            let quote: String =
                switch media.kind {
                case .image, .sticker: L10n.composerReplyPhoto()
                case .video: L10n.composerReplyVideo()
                case .audio, .file: Self.oneLine(media.body.revealForDisplay())
                }
            self.init(sender: TimelineText.sender(media.header.senderLabel), quote: quote, thumbnail: thumbnail)
        case .location(let location):
            self.init(sender: TimelineText.sender(location.header.senderLabel), quote: L10n.previewLocation())
        case .poll(let poll):
            self.init(sender: TimelineText.sender(poll.header.senderLabel), quote: Self.oneLine(L10n.previewPoll(question: poll.question)))
        case .redacted(let header):
            self.init(sender: TimelineText.sender(header.senderLabel), quote: L10n.timelineRedacted(), isRemoved: true)
        case .awaitingDecryption(let header):
            self.init(sender: TimelineText.sender(header.senderLabel), quote: L10n.timelineAwaitingDecryption())
        case .undecryptable(let header, let reason):
            self.init(sender: TimelineText.sender(header.senderLabel), quote: UndecryptableText.line(of: reason))
        case .fromUnverifiedDevice(let header):
            let sender = TimelineText.sender(header.senderLabel)
            self.init(sender: sender, quote: L10n.actionsQuoteUnverified(name: sender))
        case .outgoing, .call, .verificationRequest, .stateChange, .collapsedRun, .unsupported, .gap, .windowEdge, .boundary, .daySeparator, .readMarker:
            return nil
        }
    }

    /// The preview of `event` as `items` (the card's transcript) show it, or the waiting state while they don't.
    package static func of(_ event: EventId, in items: [TimelineItem]) -> ComposerReplyPreview {
        guard let item = TimelineItem.row(.item(.event(event)), in: items) else {
            return .waiting
        }
        return ComposerReplyPreview(item: item) ?? .waiting
    }

    /// The words the preview projection writes for a spoiler and for structure, as the conversation list's previews.
    private static var words: ProjectionVocabulary {
        ProjectionVocabulary(
            spoiler: L10n.a11ySpoiler(), hiddenSpoiler: L10n.a11yHiddenSpoiler(), quote: L10n.a11yQuote(), codeBlock: L10n.a11yCodeBlock(),
            listItem: L10n.a11yListItem(), messageLink: L10n.messageLinkLabel())
    }

    /// A kept draft is shown in the editor using the same spoiler treatment as a quote.
    package static func excerpt(_ document: RichDocument, files: [String]) -> UserText {
        let text = PlainProjection.activityText(of: document, vocabulary: words, names: NoMentionNames(), near: nil)
        let parts = files + [text.revealForDisplay()]
        return PlainProjection.line(of: parts.filter { !$0.isEmpty }.joined(separator: " · "), limit: 124)
    }

    /// The first line of `text`.
    private static func oneLine(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).first ?? "")
    }
}

extension TimelineViewController {
    /// Projects the original and its already loaded pixels without starting a second media request.
    package func composerReplyPreview(to event: EventId) -> ComposerReplyPreview {
        guard let item = TimelineItem.row(.item(.event(event)), in: displayed) else { return .waiting }
        let image = environment.media?.image(for: item.id)
        return ComposerReplyPreview(item: item, thumbnail: image, names: environment.textLayout.mentionNames) ?? .waiting
    }
}
