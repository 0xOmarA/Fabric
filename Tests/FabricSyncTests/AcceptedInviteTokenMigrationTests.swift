import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `sync` step from version 4 to 5 (DC 9.9, the accepted third-party invitation tokens): a store an older build
/// wrote already holds member events that accepted or declined an invitation, and the step records their tokens, so
/// an invitation accepted before the upgrade is not listed as pending after it.
@Suite(.scratchDirectory)
struct AcceptedInviteTokenMigrationTests {
    /// The version-4 fixture with three more member events in `!beta`: a join carrying token `tok-join`, a leave whose
    /// `unsigned.prev_content` carries `tok-left`, and a plain join. After the step `!beta` holds exactly those two
    /// tokens and `!alpha` none.
    @Test func tokensOfStoredMemberEventsAreRecordedByTheStep() async throws {
        // Arrange
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(SyncModule.id, .fourth), to: target.store.paths.store)
        let accepted = #"{"event_id":"$j","type":"m.room.member","state_key":"@carol:fixture.example","sender":"@carol:fixture.example","content":{"membership":"join","third_party_invite":{"display_name":"c...","signed":{"mxid":"@carol:fixture.example","token":"tok-join","signatures":{}}}}}"#
        let left = #"{"event_id":"$l","type":"m.room.member","state_key":"@dave:fixture.example","sender":"@dave:fixture.example","content":{"membership":"leave"},"unsigned":{"prev_content":{"membership":"join","third_party_invite":{"display_name":"d...","signed":{"mxid":"@dave:fixture.example","token":"tok-left","signatures":{}}}}}}"#
        let plain = #"{"event_id":"$p","type":"m.room.member","state_key":"@erin:fixture.example","sender":"@erin:fixture.example","content":{"membership":"join"}}"#
        let rows = [(10, accepted), (11, left), (12, plain)].map { nid, raw in
            "(\(nid), 2, 1, 'm.room.member', '@x\(nid):fixture.example', 1700000003000, 1, 1, NULL, CAST('\(raw)' AS BLOB), \(raw.utf8.count), 1, 1, 1)"
        }
        try RawStore.execute(
            """
            INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by, raw, raw_size,
              first_arrival, first_commit, timeline_entry) VALUES \(rows.joined(separator: ", "))
            """, on: target.store)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let readers = try target.readers()
        let beta = try await readers.read { snapshot throws(StoreFailure) in
            try RoomThirdPartyInvites.read(of: try! RoomId("!beta:fixture.example"), in: snapshot).acceptedTokens
        }.value
        let alpha = try await readers.read { snapshot throws(StoreFailure) in
            try RoomThirdPartyInvites.read(of: try! RoomId("!alpha:fixture.example"), in: snapshot).acceptedTokens
        }.value

        // Assert
        #expect(try RawStore.integer("SELECT version FROM schema_module WHERE module = 'sync'", on: target.store) == SyncModule.currentVersion.value)
        #expect(beta == ["tok-join", "tok-left"])
        #expect(alpha.isEmpty)
    }
}
