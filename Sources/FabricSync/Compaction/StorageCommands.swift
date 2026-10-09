package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The user opened a room for display (DC 16 "rooms not opened for 30 days"): the receipt gate's driver reports each
/// showing (PN 1.11.3), and the UI role submits this command beside the marked-unread reset, so the owner records the
/// opening in `room_opened` on the homeserver's clock. Eviction compares that time with the policy's window.
package struct RoomOpenedCommand: CommandPayload {
    /// `sync.roomOpened`.
    package static let kind = CommandKindID("sync.roomOpened")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId

    /// A command for `room`.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// The user changed the account's storage settings (DC 16): the store budget and "Keep all encrypted history on this
/// Mac". Applied by the owner at import; the next compaction trigger reads them.
package struct SetStorageSettingsCommand: CommandPayload {
    /// `sync.setStorageSettings`.
    package static let kind = CommandKindID("sync.setStorageSettings")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The settings.
    package let settings: StorageSettings

    /// A command setting `settings`.
    package init(settings: StorageSettings) {
        self.settings = settings
    }

    /// Decodes `{budgetBytes, keepAllEncryptedHistory}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let bytes = try json.decode(Int64.self, at: "budgetBytes")
        guard let budget = try? StoreBytes(bytes) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.storageSettings.budget")))
        }
        settings = StorageSettings(
            budget: budget, encryptedHistory: try json.decode(Bool.self, at: "keepAllEncryptedHistory") ? .keptAll : .evictable)
    }

    /// Encodes `{budgetBytes, keepAllEncryptedHistory}`.
    package func jsonValue() -> JSONValue {
        [
            "budgetBytes": .number(JSONNumber(settings.budget.value)),
            "keepAllEncryptedHistory": .bool(settings.encryptedHistory == .keptAll),
        ]
    }
}

/// The handlers of the storage commands, registered by the runtime with the account's homeserver clock.
///
/// ```swift
/// try StorageCommandImport(clock: homeserverClock).register(into: &handlers)
/// ```
package struct StorageCommandImport: Sendable {
    /// The homeserver's clock, which stamps openings.
    private let clock: any HomeserverClock

    /// The import over `clock`.
    package init(clock: any HomeserverClock) {
        self.clock = clock
    }

    /// Registers both handlers.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(RoomOpenedHandler(clock: clock))
        try registry.register(StorageSettingsHandler())
    }
}

/// Imports `RoomOpenedCommand`: records the opening at the homeserver's time, never moving it back. Before the first
/// response told the time, nothing is recorded (the room then counts as not opened, and it is opened again soon).
struct RoomOpenedHandler: CommandHandler {
    /// The payload.
    typealias Payload = RoomOpenedCommand
    /// The clock.
    let clock: any HomeserverClock

    /// Records the opening.
    func handle(_ command: ImportedCommand<RoomOpenedCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .known(let now) = clock.now() else {
            Log.sync.notice("room opening not recorded: the homeserver's time is not known yet")
            return
        }
        let room = try txn.intern(command.payload.room)
        try txn.execute(RoomOpenedWrite.upsert, Parameters(room, now.milliseconds), effect: .bookkeeping)
    }
}

/// Imports `SetStorageSettingsCommand` into the compaction record.
struct StorageSettingsHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetStorageSettingsCommand

    /// Writes the settings.
    func handle(_ command: ImportedCommand<SetStorageSettingsCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try CompactionRecord.read(in: txn).with(command.payload.settings).write(in: &txn)
    }
}

/// Records a room's newest opening.
enum RoomOpenedWrite: StoreStatement {
    /// Inserts the row or moves it forward.
    case upsert

    /// The room and the opening time in homeserver milliseconds.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_opened (room_nid, opened_ms) VALUES (?1, ?2)
        ON CONFLICT (room_nid) DO UPDATE SET opened_ms = max(opened_ms, excluded.opened_ms)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
