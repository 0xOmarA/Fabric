import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// Rows with version-specific semantics beyond the archived sample sessions.
/// Check each change on a copy of the last store format before it shipped.
@Suite(.scratchDirectory)
struct CryptoMigrationTests {

    @Test func roomsAnEarlierRestoreFinishedAreRestoredAgainAfterTheUpgrade() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .third)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO restore_progress (version, room_nid, state, imported, rejected) VALUES
              ('7', 1, 2, 40, 3), ('7', 2, 1, 0, 0), ('7', 3, 3, 5, 0)
            """,
            on: file)

        try await migrate(store)
        let states = try [1, 2, 3].map { room in
            try RawFile.integer("SELECT state FROM restore_progress WHERE version = '7' AND room_nid = \(room)", on: file)
        }
        let imported = try RawFile.integer("SELECT imported FROM restore_progress WHERE version = '7' AND room_nid = 1", on: file)
        let held = try RawFile.integer("SELECT count(*) FROM backup_held_copy", on: file)
        let asked = try RawFile.integer("SELECT count(*) FROM backup_fetch_asked", on: file)

        #expect(states == [1, 1, 3])
        #expect(imported == 40)
        #expect(held == 0)
        #expect(asked == 0)
    }

    @Test func versionFiveGainsAnEmptyMarkAndKeepsTheAskedSessions() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fifth)
        let file = store.store.paths.store
        try RawFile.execute("INSERT INTO backup_fetch_asked (session_id, version) VALUES ('c2Vzc2lvbg', '7')", on: file)

        try await migrate(store)
        let marks = try RawFile.integer("SELECT count(*) FROM backup_keys_mark", on: file)
        let asked = try RawFile.integer("SELECT count(*) FROM backup_fetch_asked WHERE session_id = 'c2Vzc2lvbg'", on: file)

        #expect(marks == 0)
        #expect(asked == 1)
    }

    @Test func versionSixGainsAnEmptyRecordAndKeepsItsShares() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code) VALUES ('c2Vzc2lvbg', 1, 'PHONE', 4, 0, NULL, 'm.unverified')",
            on: file)

        try await migrate(store)
        let records = try RawFile.integer("SELECT count(*) FROM withheld_share", on: file)
        let shares = try RawFile.integer("SELECT count(*) FROM key_share WHERE session_id = 'c2Vzc2lvbg' AND state = 4", on: file)

        #expect(records == 0)
        #expect(shares == 1)
    }

    @Test func versionSevenRowsKeepTheirDeviceAndReadAsRecordedBeforeReasons() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .seventh)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code) VALUES ('c2Vzc2lvbg', 1, 'PHONE', 'm.unverified')", on: file)

        try await migrate(store)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM withheld_share WHERE device_id = 'PHONE' AND from_index = 0 AND reason = \(KeyRefusalReason.recordedBeforeReasons.rawValue) AND readable_from IS NULL",
            on: file)

        #expect(kept == 1)
    }

    @Test func versionEightMovesToNineAndKeepsItsJournal() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .eighth)
        let file = store.store.paths.store
        try RawFile.execute("INSERT INTO identity_operation (operation_id, kind, step, material, keys_at_risk) VALUES (x'01', 1, 1003, x'', NULL)", on: file)

        try await migrate(store)
        let ended = try RawFile.integer("SELECT count(*) FROM identity_operation WHERE operation_id = x'01' AND step = 1003", on: file)

        #expect(ended == 1)
    }

    @Test func versionNineGainsAnEmptyRetiredTableAndKeepsItsSession() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .ninth)
        let file = store.store.paths.store
        let sessionsBefore = try RawFile.integer("SELECT count(*) FROM outbound_megolm", on: file)

        try await migrate(store)
        let retired = try RawFile.integer("SELECT count(*) FROM retired_outbound", on: file)
        let sessionsAfter = try RawFile.integer("SELECT count(*) FROM outbound_megolm", on: file)

        #expect(retired == 0)
        #expect(sessionsAfter == sessionsBefore)
    }

    @Test func versionTenDropsItsNoticesAndTheirLabels() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .tenth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO withheld_notice (session_id, sender_curve, code, received_seq) VALUES ('c2Vzc2lvbg', x'01', 'm.unverified', 1)",
            on: file)
        try RawFile.execute(
            """
            INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
            VALUES (9001, 1, 'c2Vzc2lvbg', 1, 4, CAST('m.unverified' AS BLOB), 4, 1), (9002, 1, 'b3RoZXI', 1, 2, NULL, 4, 1)
            """, on: file)

        try await migrate(store)
        let notices = try RawFile.integer("SELECT count(*) FROM withheld_notice", on: file)
        try RawFile.execute(
            "INSERT INTO withheld_notice (session_id, sender_nid, via, code, received_seq) VALUES ('c2Vzc2lvbg', 1, 1, 'm.unverified', 2)",
            on: file)
        let relabelled = try RawFile.integer("SELECT count(*) FROM undecryptable WHERE event_nid = 9001 AND reason = 1 AND reason_detail IS NULL", on: file)
        let other = try RawFile.integer("SELECT reason FROM undecryptable WHERE event_nid = 9002", on: file)

        #expect(notices == 0)
        #expect(try RawFile.integer("SELECT count(*) FROM withheld_notice WHERE sender_nid = 1", on: file) == 1)
        #expect(relabelled == 1)
        #expect(other == 2)
    }

    @Test func versionElevenGainsTheCatchUpAndKeepsItsShares() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .eleventh)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code)
            VALUES ('c2Vzc2lvbg', 7, 'PHONE', 4, 3, NULL, 'm.unverified')
            """, on: file)
        try RawFile.execute("INSERT INTO sharing_policy_account (id, policy) VALUES (1, 2)", on: file)

        try await migrate(store)
        let marks = try RawFile.integer("SELECT count(*) FROM share_catch_up", on: file)
        let shares = try RawFile.integer("SELECT count(*) FROM key_share WHERE user_nid = 7 AND state = 4 AND from_index = 3", on: file)
        let index = try RawFile.integer("SELECT count(*) FROM sqlite_schema WHERE type = 'index' AND name = 'key_share_by_user'", on: file)
        try RawFile.execute("UPDATE sharing_policy_account SET policy = 4 WHERE id = 1", on: file)
        let policy = try RawFile.integer("SELECT policy FROM sharing_policy_account WHERE id = 1", on: file)

        #expect(marks == 0)
        #expect(shares == 1)
        #expect(index == 1)
        #expect(policy == 4)
    }

    @Test func versionTwelveRequestsReadNoAsksAndNoTime() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .twelfth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO key_request (session_id, request_id, room_nid, state, intent_id) VALUES ('c2Vzc2lvbg', 'req-1', 1, 2, NULL)", on: file)

        try await migrate(store)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM key_request WHERE session_id = 'c2Vzc2lvbg' AND request_id = 'req-1' AND state = 2 AND asks = 0 AND asked_at IS NULL",
            on: file)
        try RawFile.execute("UPDATE key_request SET asks = 1, asked_at = 1793005200000 WHERE session_id = 'c2Vzc2lvbg'", on: file)
        let stored = try RawFile.integer("SELECT count(*) FROM key_request WHERE asks = 1 AND asked_at = 1793005200000", on: file)

        #expect(kept == 1)
        #expect(stored == 1)
    }

    @Test func versionThirteenGainsTheWrongListingsAndKeepsItsShares() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .thirteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason)
            VALUES ('c2Vzc2lvbg', 7, 'PHONE', 'm.unverified', 3, 1)
            """, on: file)

        try await migrate(store)
        let listings = try RawFile.integer("SELECT count(*) FROM wrong_listing", on: file)
        let kept = try RawFile.integer("SELECT count(*) FROM withheld_share WHERE user_nid = 7 AND reason = 1 AND from_index = 3", on: file)
        try RawFile.execute("INSERT INTO wrong_listing (user_nid, device_id, reason) VALUES (7, 'ODD', 2)", on: file)
        try RawFile.execute(
            """
            INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason)
            VALUES ('c2Vzc2lvbg', 7, 'ODD', 'm.unverified', 3, 7)
            """, on: file)
        let listed = try RawFile.integer("SELECT count(*) FROM wrong_listing WHERE user_nid = 7 AND device_id = 'ODD' AND reason = 2", on: file)
        let recorded = try RawFile.integer("SELECT count(*) FROM withheld_share WHERE device_id = 'ODD' AND reason = 7", on: file)

        #expect(listings == 0)
        #expect(kept == 1)
        #expect(listed == 1)
        #expect(recorded == 1)
    }

    @Test func versionFourteenKeepsItsBackupStateAndTakesAnUnusableVersion() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fourteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT OR REPLACE INTO backup_state (id, version, read_state, auth_data, trust, generation, preference)
            VALUES (1, '7', 2, CAST('{"public_key":"AAAA"}' AS BLOB), 4, 3, 2)
            """, on: file)

        try await migrate(store)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM backup_state WHERE version = '7' AND read_state = 2 AND trust = 4 AND generation = 3 AND preference = 2", on: file)
        try RawFile.execute("UPDATE backup_state SET version = '8', read_state = 4, auth_data = NULL, trust = 5, generation = 4 WHERE id = 1", on: file)
        let unusable = try RawFile.integer("SELECT count(*) FROM backup_state WHERE version = '8' AND read_state = 4 AND auth_data IS NULL", on: file)

        #expect(kept == 1)
        #expect(unusable == 1)
    }

    @Test func versionFifteenDiscardsSettledKeysAndTheOwnerSealsTheRest() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fifteenth)
        let file = store.store.paths.store
        let fileHex = HistoryBundleSealingTests.file.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        try RawFile.execute(
            "INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state) VALUES (9001, 9002, x'\(fileHex)', 1, 1), (9001, 9003, x'\(fileHex)', 1, 3)",
            on: file)

        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        let waitingClear = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9002 AND file_form = 1", on: file)
        let importedDiscarded = try RawFile.integer(
            "SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9003 AND file_form = 3 AND length(file) = 0 AND state = 3", on: file)
        let sealed = try await CryptoStore.write(writer) { txn throws(StoreFailure) in try PendingBundleStore.sealClearFiles(in: &txn) }.value
        await writer.release()
        let keys = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE instr(file, x'\(HistoryBundleSealingTests.keyHex)') > 0", on: file)
        let forms = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9002 AND file_form = 2", on: file)

        #expect(waitingClear == 1)
        #expect(importedDiscarded == 1)
        #expect(sealed == 1)
        #expect(keys == 0)
        #expect(forms == 1)
    }

    @Test func versionSixteenKeepsEveryRequestAsItWas() async throws {
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO incoming_request (requester, request_id, kind, subject, state) VALUES ('PHONE', 'r1', 1, x'73', 1), ('PHONE', 'r2', 1, x'73', 2)",
            on: file)

        try await migrate(store)
        let open = try RawFile.integer("SELECT count(*) FROM incoming_request WHERE request_id = 'r1' AND state = 1 AND answer_batch IS NULL", on: file)
        let answered = try RawFile.integer("SELECT count(*) FROM incoming_request WHERE request_id = 'r2' AND state = 2 AND answer_batch IS NULL", on: file)

        #expect(open == 1)
        #expect(answered == 1)
    }

    private func migrate(_ store: CryptoStore) async throws {
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: .random(), context: CryptoStore.context)
        await writer.release()
    }
}
