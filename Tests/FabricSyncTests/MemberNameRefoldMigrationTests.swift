import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Sync version 12's migration (hostile-input A8): a store version 11 wrote holds a case and diacritic fold in
/// `room_member.name_fold` and member names compared byte for byte; the schema step indexes the key and names every
/// room with members or a pending invitation, and `MemberNameRefoldJob` then writes each member's look-alike key and the room's names.
@Suite(.serialized, .scratchDirectory)
struct MemberNameRefoldMigrationTests {
    /// The checked-in `sync` version 11 store, with Alice ("Alice") and Bob ("Аlice", a Cyrillic "А") joined to
    /// Alpha under names version 11 told apart: after the step Alpha is named for the refold and the index exists; after
    /// the job both names carry their user IDs, each member's `name_fold` is the key of their name, and nothing is left.
    @Test func aVersionElevenStoreGetsLookAlikeKeysAndNames() async throws {
        // Arrange
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(.sync, .eleventh), to: target.store.paths.store)
        let member = { (user: String, name: String) in
            """
            INSERT OR REPLACE INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold)
            SELECT r.room_nid, u.user_nid, u.user_id, 1, '\(name)', NULL, lower('\(name)') FROM room_ref AS r, user_ref AS u
            WHERE r.room_id = '!alpha:fixture.example' AND u.user_id = '\(user)';
            INSERT OR REPLACE INTO member_display (room_nid, user_nid, name)
            SELECT r.room_nid, u.user_nid, '\(name)' FROM room_ref AS r, user_ref AS u
            WHERE r.room_id = '!alpha:fixture.example' AND u.user_id = '\(user)';
            """
        }
        try RawStore.execute(member("@alice:fixture.example", "Alice") + member("@bob:fixture.example", "\u{0410}lice"), on: target.store)
        try RawStore.execute(
            """
            INSERT INTO room_ref (room_id) VALUES ('!invited:fixture.example');
            INSERT OR REPLACE INTO room_invite (room_nid, kind, stripped, inviter_nid, digest, received_commit)
            SELECT room_nid, 1, CAST('[]' AS BLOB), NULL, x'00', 1 FROM room_ref WHERE room_id = '!invited:fixture.example';
            """, on: target.store)
        let writer = try await target.writer()

        // Act
        let report = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        let named = try RawStore.integer("SELECT count(*) FROM member_name_refold", on: target.store)
        let invitationNamed = try RawStore.integer(
            "SELECT count(*) FROM member_name_refold AS f JOIN room_ref AS r ON r.room_nid = f.room_nid WHERE r.room_id = '!invited:fixture.example'",
            on: target.store)
        let index = try RawStore.integer("SELECT count(*) FROM sqlite_schema WHERE type = 'index' AND name = 'room_member_by_fold'", on: target.store)
        var jobs = DeferredJobRegistry()
        try jobs.register(MemberNameRefoldJob())
        let drained = try await JobDrain(writer: writer, readers: try target.readers(), jobs: jobs, role: .app, time: ManualTimeSource().timeSource).drainAvailable()
        await writer.release()
        let left = try RawStore.integer("SELECT count(*) FROM member_name_refold", on: target.store)
        let names = try Self.texts(
            """
            SELECT d.name FROM member_display AS d JOIN user_ref AS u ON u.user_nid = d.user_nid JOIN room_ref AS r ON r.room_nid = d.room_nid
            WHERE r.room_id = '!alpha:fixture.example' AND u.user_id IN ('@alice:fixture.example', '@bob:fixture.example') ORDER BY u.user_id
            """, on: target.store)
        let folds = try Self.texts(
            """
            SELECT m.name_fold FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid
            WHERE r.room_id = '!alpha:fixture.example' AND m.user_id IN ('@alice:fixture.example', '@bob:fixture.example') ORDER BY m.user_id
            """, on: target.store)

        // Assert
        #expect(
            report.applied.filter { $0.module == SyncModule.id }.map(\.kind).suffix(7)
                == [
                    .stepped(from: .eleventh, .schemaOnly), .stepped(from: .twelfth, .schemaOnly), .stepped(from: .thirteenth, .schemaOnly),
                    .stepped(from: .fourteenth, .schemaOnly), .stepped(from: SyncModule.unreadIndexVersion.previous, .schemaOnly),
                    .stepped(from: .sixteenth, .schemaOnly), .stepped(from: SyncModule.ownEmojiVersion.previous, .schemaOnly),
                ])
        #expect(named >= 1)
        #expect(invitationNamed == 1)
        #expect(index == 1)
        #expect(!drained.chunks.isEmpty)
        #expect(left == 0)
        #expect(names == ["Alice (@alice:fixture.example)", "\u{0410}lice (@bob:fixture.example)"])
        #expect(folds == [DisplayNames.key("Alice"), DisplayNames.key("Alice")])
    }

    /// The first column of every row of `sql` as text, on a plain connection.
    private static func texts(_ sql: String, on store: StoreLocation) throws -> [String] {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached(sql)
        var values: [String] = []
        while try statement.step() == .row {
            switch statement.column(at: 0) {
            case .text(let value): values.append(value)
            default: values.append("?")
            }
        }
        return values
    }
}
