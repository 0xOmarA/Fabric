internal import FabricE2EE
package import FabricWork

/// Registers the send pipeline with an account's runtime (DC 12, backbone 10.3): the kinds `sync.stagedMedia`,
/// `sync.sendRoomEvent`, `sync.redact`, `sync.setState`, `sync.setRoomPhoto`, `sync.membership`, `sync.createRoom` and
/// `sync.openDM`, and
/// the handlers of their commands and of the queue commands (edit, cancel, retry).
///
/// The registry passed to `register(into:)` must already hold EI's kinds the encryption service creates
/// (`SendToDeviceKind`, `ClaimKeysKind`, `QueryKeysKind`, `CompleteSharesKind`), the history share an invite to an
/// encrypted room creates for a full account (`ShareHistoryKind`, EI 1.30) and the shared-document edit kinds
/// `sync.openDM` and an accepted direct invite's `sync.membership` queue their `m.direct` edits through; the handler
/// registration takes the finished registry. EI's `VerificationService` reaches the pipeline through
/// `VerificationRoomSends` (its in-room transport) and the context (a sent request's event ID).
/// `sync.sendRoomEvent`'s handler queues the `m.recent_emoji` uses of each send through the same shared-document kinds.
///
/// ```swift
/// let pipeline = SendPipeline(context: context)
/// try pipeline.register(into: &kinds)
/// try pipeline.register(into: &handlers, kinds: kinds)
/// ```
package struct SendPipeline: Sendable {
    /// The kinds' dependencies.
    private let context: SendContext
    /// The variant of the account's access (DC 9.10).
    private let profile: DataCoreProfile

    /// A full account's pipeline over `context`.
    package init(context: SendContext) {
        self.init(context: context, profile: .member)
    }

    /// A pipeline over `context` composed for `profile`.
    package init(context: SendContext, profile: DataCoreProfile) {
        self.context = context
        self.profile = profile
    }

    /// Registers the kinds; `sync.stagedMedia` first, so the send's recording can create its holds, `sync.setRoomPhoto`
    /// after `sync.setState`, whose intent its upload's recording queues, and `sync.sendRoomEvent` before the room
    /// creations, so a direct chat created for a verification can queue its request.
    package func register(into kinds: inout IntentKindRegistry) throws(IntentRegistrationError) {
        try kinds.register(StagedMediaKind(staging: context.staging))
        try kinds.register(
            SendRoomEventKind(
                context: context, creator: IntentCreator(kinds: kinds),
                emoji: EmojiUseRecording(record: profile.recentEmoji, documents: SharedDocumentImport(kinds: kinds))))
        try kinds.register(RedactKind(device: context.device, sender: context.sender, route: profile.redaction))
        try kinds.register(SetStateKind(device: context.device, sender: context.sender))
        try kinds.register(SetRoomPhotoKind(context: context, creator: IntentCreator(kinds: kinds)))
        try kinds.register(MembershipKind(device: context.device, sender: context.sender, kinds: kinds, route: profile.membership, versions: context.versions))
        try kinds.register(JoinAddressKind(device: context.device, sender: context.sender, versions: context.versions))
        try kinds.register(CreateRoomKind(device: context.device, sender: context.sender, kinds: kinds, identity: context.identity))
        try kinds.register(OpenDMKind(device: context.device, sender: context.sender, kinds: kinds, verification: context.verification))
    }

    /// Registers the command handlers over the finished `kinds`.
    package func register(into handlers: inout CommandHandlerRegistry, kinds: IntentKindRegistry) throws(CommandRegistrationError) {
        let creator = IntentCreator(kinds: kinds)
        let queue = QueueEditing(creator: creator, control: IntentControl(kinds: kinds), shareWatches: context.shareWatches, transfers: context.transfers)
        let sends = SendRoomEventHandler(creator: creator)
        try handlers.register(sends)
        try handlers.register(NotificationReplyHandler(sends: sends))
        try handlers.register(EditOutgoingHandler(queue: queue))
        try handlers.register(CancelOutgoingHandler(queue: queue))
        try handlers.register(RetryOutgoingHandler(queue: queue))
        try handlers.register(RedactHandler(queue: queue))
        try handlers.register(SetStateHandler(creator: creator))
        try handlers.register(RetryEncryptionChangeHandler(control: IntentControl(kinds: kinds)))
        try handlers.register(KeepUnencryptedHandler(control: IntentControl(kinds: kinds)))
        try handlers.register(SetRoomPhotoHandler(creator: creator))
        try handlers.register(
            MembershipHandler(
                creator: creator, control: IntentControl(kinds: kinds), account: context.device.user, history: profile.inviteHistory, queue: queue))
        try handlers.register(CreateRoomHandler(creator: creator))
        try handlers.register(OpenDMHandler(creator: creator))
        try handlers.register(JoinAddressHandler(creator: creator))
    }
}
