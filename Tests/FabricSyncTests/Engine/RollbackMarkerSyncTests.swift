import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The rollback markers' account data through the sync engine (EI 1.7): an older build's per-device
/// `app.fabric.rollback_marker.<device_id>` that sync delivers with content queues one identity-document edit that
/// empties it, however often it is delivered while that edit is live; one already empty queues nothing. Weaker oracle:
/// the responses are scripted as a spec-following server sends global account data.
@Suite(.scratchDirectory)
struct RollbackMarkerSyncTests {
    /// An older build's marker of a device that signed in before, and the same document emptied.
    @Test func olderBuildsMarkerIsEmptiedOnceAndAnEmptyOneIsLeftAlone() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let old = #"{"type":"app.fabric.rollback_marker.OLDDEVICE","content":{"store_id":"00112233445566778899aabbccddeeff","watermark":4,"v":1}}"#
        let emptied = #"{"type":"app.fabric.rollback_marker.GONEDEVICE","content":{}}"#
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", accountData: [old, emptied])))

        // Act
        try await local.apply(through: "s1")
        let afterFirst = try await Self.retirements(local)
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", accountData: [old])))
        try await local.apply(through: "s2")
        let afterSecond = try await Self.retirements(local)

        // Assert
        #expect(afterFirst == ["app.fabric.rollback_marker.OLDDEVICE"])
        #expect(afterSecond == afterFirst)
    }

    /// The natural keys of the identity-document edits queued so far.
    private static func retirements(_ local: LocalEngine) async throws -> [String] {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(IdentityEditKeyQuery.all, NoBindings()) }.map(\.natural)
    }
}

/// The identity-document edits.
private enum IdentityEditKeyQuery: StoreQuery {
    /// Every one, oldest first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One key.
    typealias Row = IdentityEditKey

    /// The SQL.
    var sql: StaticString { "SELECT idempotency_key FROM intent WHERE kind = 'sync.identityDocumentEdit' ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One edit's natural key.
private struct IdentityEditKey: SQLRowDecodable, Sendable {
    /// The text after the kind and its zero separator.
    let natural: String

    /// Decodes the idempotency key bytes.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let bytes = try row.blob(0)
        natural = String(decoding: bytes.drop { $0 != 0 }.dropFirst(), as: UTF8.self)
    }
}
