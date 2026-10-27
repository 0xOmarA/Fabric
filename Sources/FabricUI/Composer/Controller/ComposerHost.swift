package import FabricCore
package import FabricPresentation
package import FabricRichText

/// What a composer asks of the room view that hosts it: the parts of a key's effect that reach beyond the composer.
package protocol ComposerHost: AnyObject {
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
    /// The user sent the composer with these attachment chips: the host sends each as a file (ES 1.5.7); the chips are
    /// already gone from the composer.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment])
    /// The user reached for `action`, which the account is not offered (a guest pasting or dropping a file, ES 1.4.7):
    /// the host shows the explanation sheet.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction)
}

/// The answer to "which message would Up edit".
nonisolated package enum EditableMessageLookup: Sendable, Equatable {
    /// No own message to edit.
    case none
    /// This message.
    case message(EditableMessage)
}

/// An own message loaded for editing.
nonisolated package struct EditableMessage: Sendable, Equatable {
    /// The message.
    package let event: EventId
    /// Its content as the composer edits it (Fabric's subset round-trips losslessly, RENDER-04).
    package let document: RichDocument
    /// The mentions its shown revision makes, so the edit's outer `m.mentions` pings only the users it adds.
    package let mentions: DocumentMentions

    /// A message from its parts.
    package init(event: EventId, document: RichDocument, mentions: DocumentMentions) {
        self.event = event
        self.document = document
        self.mentions = mentions
    }
}

/// The questions a composer asks the user; sheets in the app, scripted answers in tests.
package protocol ComposerPrompting: AnyObject {
    /// "/name isn't a command. Send it as text?"
    func composerAsksToSendUnknownCommand(_ name: String, answer: @escaping @MainActor (PromptAnswer) -> Void)
    /// "This text is too long to paste. Send it as a file?"
    func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void)
    /// The address of a link for the selection.
    func composerAsksForLink(answer: @escaping @MainActor (LinkAnswer) -> Void)
}

/// A yes-or-no answer.
nonisolated package enum PromptAnswer: Sendable, Equatable {
    /// The user confirmed.
    case confirmed
    /// The user cancelled.
    case cancelled
}

/// The answer to a link prompt.
nonisolated package enum LinkAnswer: Sendable, Equatable {
    /// The user entered an address with an allowlisted scheme.
    case link(LinkURL)
    /// The user cancelled.
    case cancelled
}

/// Everything a composer is built from.
package struct ComposerConfiguration {
    /// The model (room, mode, sender).
    package let model: ComposerModel
    /// Which draft this composer keeps.
    package let draftKey: DraftKey
    /// Where drafts are kept.
    package let drafts: any DraftStoring
    /// Where autocomplete suggestions come from.
    package let suggestions: any AutocompleteSource
    /// Fonts and paragraph styles.
    package let typography: ComposerTypography
    /// How the draft saver waits (`Task.sleep` in the app).
    package let wait: @Sendable (Duration) async -> Void
    /// The clock instants composing signals are measured with.
    package let now: @MainActor () -> ContinuousClock.Instant

    /// A configuration from its parts, waiting with `Task.sleep` and reading the continuous clock by default.
    package init(
        model: ComposerModel, draftKey: DraftKey, drafts: any DraftStoring, suggestions: any AutocompleteSource,
        typography: ComposerTypography = .standard, wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.model = model
        self.draftKey = draftKey
        self.drafts = drafts
        self.suggestions = suggestions
        self.typography = typography
        self.wait = wait
        self.now = now
    }
}
