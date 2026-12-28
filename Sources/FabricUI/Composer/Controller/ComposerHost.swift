package import FabricCore
package import FabricPlatform
package import FabricPresentation
package import FabricRichText
package import FabricSync
package import FabricWork

/// What a composer asks of the room view that hosts it: the parts of a key's effect that reach beyond the composer.
package protocol ComposerHost: AnyObject {
    /// The person committed a text edit in the composer.
    func composerDidEditText(_ composer: ComposerController)
    /// The last own message of the room or thread, for Up in an empty composer; `.none` when there is none to edit.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup
    /// Carries out a slash command that is not a message (membership, topic, join).
    func composer(_ composer: ComposerController, perform action: SlashAction)
    /// Gives focus back to the owner before the composer (Escape with nothing to cancel).
    func composerReturnFocus(_ composer: ComposerController)
    /// Moves focus along the key-view loop.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection)
    /// The user chose to send pasted long text as a file.
    func composer(_ composer: ComposerController, sendAsFile text: String)
    /// The attachment chips changed.
    func composerAttachmentsChanged(_ composer: ComposerController)
    /// The user sent the composer with these attachment chips: the host sends each as a file (ES 1.5.7) placed as
    /// `placement` says (the thread, or the reply being written), so a file relates as the text beside it would; the
    /// chips are already gone from the composer.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement)
    /// The user reached for `action`, which the account is not offered (a guest pasting or dropping a file, ES 1.4.7):
    /// the host shows the explanation sheet.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction)
    /// Up in the empty composer (or ⌘E) chose `message`: the host edits it in place in its row (DESIGN.md C61,
    /// `InlineEditor`), and the composer keeps what it holds.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage)
}

extension ComposerHost {
    /// Hosts without a reading position have nothing to preserve when typing starts.
    package func composerDidEditText(_ composer: ComposerController) {}
}

/// The answer to "which message would Up edit".
nonisolated package enum EditableMessageLookup: Sendable, Equatable {
    /// No own message to edit.
    case none
    case message(EditableMessage)
}

/// An own message loaded for editing.
nonisolated package struct EditableMessage: Sendable, Equatable {
    /// A transaction is resolved to its server event only by the matching timeline row.
    private(set) var target: TimelineItemID
    package var event: EventId? {
        if case .event(let event) = target { return event }
        return nil
    }

    mutating func accepted(as event: EventId) {
        target = .event(event)
    }

    /// Its content as the composer edits it (Fabric's subset round-trips losslessly, RENDER-04).
    package let document: RichDocument
    /// The mentions its shown revision makes, so the edit's outer `m.mentions` pings only the users it adds.
    package let mentions: DocumentMentions

    /// The shown revision's wire type and optional editable Markdown.
    package let original: ComposerEditOriginal

    /// An edit from a timeline row, shared by the room, thread and keyboard entry points.
    package init(_ message: MessageItem) {
        let kind: TextMsgtype = switch message.style {
        case .emote: .emote
        case .notice: .notice
        case .text, .serverNotice: .text
        }
        self.init(event: message.header.event, document: message.editingDocument, mentions: message.mentions, body: message.editingBody, kind: kind)
    }

    package init(event: EventId, document: RichDocument, mentions: DocumentMentions, body: UserText? = nil, kind: TextMsgtype = .text) {
        self.init(target: .event(event), document: document, mentions: mentions, body: body, kind: kind)
    }

    init(target: TimelineItemID, document: RichDocument, mentions: DocumentMentions, body: UserText?, kind: TextMsgtype) {
        self.target = target
        self.document = document
        self.mentions = mentions
        original = ComposerEditOriginal(kind: kind, body: body, document: document)
    }
}

/// The questions a composer asks the user; sheets in the app, scripted answers in tests.
package protocol ComposerPrompting: AnyObject {
    /// "/name isn't a command. Send it as text?"
    func composerAsksToSendUnknownCommand(_ name: String, answer: @escaping @MainActor (PromptAnswer) -> Void)
    /// "This text is too long to paste. Send it as a file?"
    func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void)
    /// Edit the link under the selection or start a new one with the selected words.
    func composerAsksForLink(text: String, existingAddress: String?, answer: @escaping @MainActor (LinkAnswer) -> Void)
}

/// A yes-or-no answer.
nonisolated package enum PromptAnswer: Sendable, Equatable {
    case confirmed
    /// The user cancelled.
    case cancelled
}

/// The answer to a link prompt.
nonisolated package enum LinkAnswer: Sendable, Equatable {
    /// The user entered an address with an allowlisted scheme, and the words the link shows (empty: the address).
    case link(LinkURL, text: String)
    /// Keep the displayed text and its other formatting.
    case remove
    /// The user cancelled.
    case cancelled
}

/// Everything a composer is built from.
package struct ComposerConfiguration {
    /// The model (room, mode, sender).
    package let model: ComposerModel
    /// Which draft this composer keeps; none for New Message's composer before its conversation exists.
    package let draftKey: TimelineKey?
    /// Where drafts are kept.
    package let drafts: any DraftStoring
    /// Where autocomplete suggestions come from.
    package let suggestions: any AutocompleteSource
    /// Fonts and paragraph styles.
    package let typography: ComposerTypography
    /// The clocks the draft saver waits on and composing signals are measured with (backbone 3.7, CR-W13-41).
    package let time: TimeSource
    /// Whether the autocomplete popup goes on screen or is recorded off screen.
    package let presentation: SurfacePresentation
    /// Where the window's attention facts come from: the suggestion list hides while the app is inactive unless a test
    /// copy's stand-in attends.
    package let attention: AttentionReading
    /// Whether the account recorded a send whose draft outlived it.
    package let sent: any SentTransactionReading

    /// A configuration from its parts, its draft delay and signal instants on `time`, its popup shown as
    /// `presentation` says.
    package init(
        model: ComposerModel, draftKey: TimelineKey?, drafts: any DraftStoring, suggestions: any AutocompleteSource,
        typography: ComposerTypography = .standard, time: TimeSource, presentation: SurfacePresentation, attention: AttentionReading = .observed,
        sent: any SentTransactionReading = NoSentTransactions()
    ) {
        self.model = model
        self.draftKey = draftKey
        self.drafts = drafts
        self.suggestions = suggestions
        self.typography = typography
        self.time = time
        self.presentation = presentation
        self.attention = attention
        self.sent = sent
    }
}

/// Starts New Message's conversation when its composer first sends (DESIGN.md 3.17.1): nothing exists on the server
/// before that send. The starter creates the conversation with `message` as its first message (or sends it into the
/// conversation that came to exist meanwhile), then sends `attachments` there, and answers once the server made the
/// conversation or refused it.
@MainActor
package protocol ConversationStarting: AnyObject {
    /// Asks before the first send creates a conversation and invites its recipients.
    func confirmCreation(_ proceed: @escaping @MainActor () -> Void)

    /// Starts the conversation with `message` (none for an attachment-only send) and `attachments`.
    func start(with message: FirstMessage?, attachments: [ComposerAttachment]) async -> ConversationStart
}

/// How starting New Message's conversation ended.
nonisolated package enum ConversationStart: Sendable, Equatable {
    /// The conversation exists and the message is on its way.
    case started
    /// The draft is no longer current. No creation was submitted.
    case cancelled
    /// The inbox could not record the creation; nothing was asked of the server.
    case notRecorded(CommandSubmitFailure)
    /// The server did not make the conversation; the sentence says why.
    case notStarted(String)
}
