package import FabricWork

/// Registers the room-administration kinds with an account's runtime (DC 12.1, backbone 10.3):
/// `sync.migrateRoomSettings` and `sync.roomAdmin`, and the handlers of their commands.
///
/// The registry passed to `register(into:)` must already hold the shared-document edit kinds
/// (`SharedDocumentEditKind<UserDocuments>`), which the settings migration queues its edits through; the
/// handler registration takes the finished registry. `sync.migrateRoomSettings` is registered first, because an
/// upgrade creates it.
///
/// ```swift
/// let pipeline = RoomAdminPipeline(context: RoomAdminContext(device: own, sender: coordinator, readers: readers, feed: feed, time: time))
/// try pipeline.register(into: &kinds)
/// try pipeline.register(into: &handlers, kinds: kinds)
/// ```
package struct RoomAdminPipeline: Sendable {
    /// The kinds' dependencies.
    private let context: RoomAdminContext
    /// How long the settings migration waits for the user's join of the successor.
    private let successorWait: SuccessorWait
    /// The variant of the account's access (DC 9.10).
    private let profile: DataCoreProfile

    /// A full account's pipeline over `context`, whose settings migration gives up waiting for a join after
    /// `successorWait`.
    package init(context: RoomAdminContext, successorWait: SuccessorWait = .standard) {
        self.init(context: context, successorWait: successorWait, profile: .member)
    }

    /// A pipeline composed for `profile`.
    package init(context: RoomAdminContext, successorWait: SuccessorWait, profile: DataCoreProfile) {
        self.context = context
        self.successorWait = successorWait
        self.profile = profile
    }

    /// Registers the kinds, the migration first.
    package func register(into kinds: inout IntentKindRegistry) throws(IntentRegistrationError) {
        try kinds.register(
            MigrateRoomSettingsKind(
                context: context, documents: SharedDocumentImport(kinds: kinds), wait: successorWait, carry: profile.settingsCarry))
        try kinds.register(RoomAdminKind(context: context, creator: IntentCreator(kinds: kinds)))
    }

    /// Registers the command handlers over the finished `kinds`.
    package func register(into handlers: inout CommandHandlerRegistry, kinds: IntentKindRegistry) throws(CommandRegistrationError) {
        let creator = IntentCreator(kinds: kinds)
        try handlers.register(RoomAdminHandler(creator: creator))
        try handlers.register(MigrateRoomSettingsHandler(creator: creator))
    }
}
