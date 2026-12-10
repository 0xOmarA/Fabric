import FabricCore
import FabricStore
import FabricSync
import Foundation

/// Writes `FixtureContent`'s sample rows into a fresh account store of DC's modules.
///
/// Interning runs first through the real `WriteTransaction.intern`, so in a fresh store the rooms are 1 and 2,
/// the users 1 and 2 and the events 1 to 3; the sample rows refer to those integers literally, and the
/// samples read after migration check that the interned identifiers still resolve to them.
enum FixtureSeeding {
    /// Seeds the samples of `module` through `writer`.
    static func seed(_ module: SchemaModuleID, writer: FencedWriter) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try internSamples(&txn)
            for statement in FixtureInsert.allCases where statement.module == module {
                try txn.execute(statement, NoBindings(), effect: .bookkeeping)
            }
            if module == .dataCore {
                try txn.startMigrationJob(FixtureContent.job, total: 10)
                try txn.execute(FixtureJobProgress.advance, NoBindings(), effect: .bookkeeping)
            }
        }
    }

    /// Writes the inbox fixture's command.
    static func seedInbox(_ inbox: InboxWriter) async throws {
        _ = try await inbox.append(
            InboxCommand(
                id: FixtureContent.commandID, kind: InboxCommandKind("fixture.send"), payloadVersion: try PayloadVersion(1),
                lane: .serial("room:!alpha:fixture.example"), envelope: Array("{\"body\":\"fixture\"}".utf8), origin: .app,
                trace: try TraceID(bytes: Array(repeating: 7, count: 16)), stamp: FixtureContent.inboxStamp))
    }

    /// Interns the sample rooms, users and events in order.
    private static func internSamples(_ txn: inout WriteTransaction) throws(StoreFailure) {
        var rooms: [RoomNid] = []
        for room in FixtureContent.rooms {
            rooms.append(try txn.intern(try FixtureIDs.room(room)))
        }
        for user in FixtureContent.users {
            _ = try txn.intern(try FixtureIDs.user(user))
        }
        for event in FixtureContent.events {
            _ = try txn.intern(try FixtureIDs.event(event.id), receivedIn: rooms[event.room])
        }
    }
}

/// The literal sample rows, one case per row group, tagged with the module whose tables they fill.
enum FixtureInsert: StoreStatement, CaseIterable {
    /// `store_identity`.
    case storeIdentity
    /// `quarantine` and its item.
    case quarantine
    /// `quarantine_item`.
    case quarantineItem
    /// `sync_position`.
    case syncPosition
    /// `room_meta`.
    case roomMeta
    /// `event`.
    case events
    /// `timeline_sequence`.
    case sequence
    /// `timeline_gap`.
    case gap
    /// `timeline_item`.
    case items
    /// `room_state`.
    case roomState
    /// `room_member`.
    case roomMember
    /// `room_member_count`.
    case roomMemberCount
    /// `room_encryption`, with the rotation limits of the encrypted room.
    case roomEncryption
    /// `receipt`.
    case receipt
    /// `account_data`.
    case accountData
    /// `room_summary`.
    case summaries
    /// `room_unread`.
    case unread
    /// `room_list_entry`.
    case listEntries
    /// `search_doc`.
    case searchDoc
    /// `search_fts`.
    case searchTokens
    /// `search_coverage`.
    case searchCoverage
    /// `room_directory_word`.
    case roomDirectory
    /// `intent`.
    case intent
    /// `job_mark`.
    case jobMark
    /// `intent_bound` (work version 5): the sample intent was made 2026-11-15 00:00 UTC and had waited ten minutes at its
    /// mark, in a boot whose continuous clock read 5,000 s then.
    case intentBound

    /// No parameters: the rows are literals.
    typealias Bindings = NoBindings

    /// The module whose tables the rows fill.
    var module: SchemaModuleID {
        switch self {
        case .storeIdentity: .dataCore
        case .quarantine, .quarantineItem: .core
        case .syncPosition, .roomMeta, .events, .sequence, .gap, .items, .roomState, .roomMember, .roomMemberCount, .roomEncryption,
            .receipt, .accountData, .summaries, .unread, .listEntries:
            .sync
        case .searchDoc, .searchTokens, .searchCoverage, .roomDirectory: .search
        case .intent, .jobMark, .intentBound: SchemaModuleID("work")
        }
    }

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .storeIdentity:
            "INSERT INTO store_identity (id, user_nid, device_id, created_build) VALUES (1, 1, 'FIXTUREDEV', 1)"
        case .quarantine:
            """
            INSERT INTO quarantine (scope, first_commit, last_commit, deltas, failure, first_raw)
            VALUES ('room:!alpha:fixture.example', 1, 2, 2, 'constraint', CAST('{"rooms":{}}' AS BLOB))
            """
        case .quarantineItem:
            """
            INSERT INTO quarantine_item (scope, item_key, raw, commit_seq)
            VALUES ('room:!alpha:fixture.example', 'receipt:m.read', CAST('{}' AS BLOB), 2)
            """
        case .syncPosition:
            """
            INSERT INTO sync_position VALUES
              (1, 2, 's72_fixture', 3, x'ABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABAB', x'01010101010101010101010101010101',
               86400000000000)
            """
        case .roomMeta:
            """
            INSERT INTO room_meta VALUES
              (1, 1, 1, 1, 2, 3, 2, NULL, 1, 2, 1, NULL, 3, 1, 0),
              (2, 2, 1, 1, 1, NULL, 1, NULL, 1, 1, 1, 1, 2, 1, 0)
            """
        case .events:
            """
            INSERT INTO event VALUES
              (1, 1, 1, 'm.room.message', NULL, 1700000000000, 1, 1, NULL, CAST('{"event_id":"$a1"}' AS BLOB), 18, 1, 1, 2),
              (2, 1, 2, 'm.room.message', NULL, 1700000001000, 1, 1, NULL, CAST('{"event_id":"$a2"}' AS BLOB), 18, 1, 1, 2),
              (3, 2, 1, 'm.room.member', '@alice:fixture.example', 1700000002000, 1, 1, NULL,
               CAST('{"event_id":"$b1"}' AS BLOB), 18, 1, 1, 1)
            """
        case .sequence:
            "INSERT INTO timeline_sequence VALUES (1, 1, 1, 1, 1)"
        case .gap:
            "INSERT INTO timeline_gap VALUES (1, 1, 'p_back', NULL, 1, 1, 0, NULL, 1)"
        case .items:
            """
            INSERT INTO timeline_item VALUES
              (1, x'20', 2, NULL, 1, NULL, 1), (1, x'40', 1, 1, NULL, NULL, 1), (1, x'80', 1, 2, NULL, NULL, 1)
            """
        case .roomState:
            "INSERT INTO room_state VALUES (2, 'm.room.member', '@alice:fixture.example', 3, 1, 2, 1)"
        case .roomMember:
            "INSERT INTO room_member VALUES (2, 1, '@alice:fixture.example', 1, 'Alice', NULL, 'alice')"
        case .roomMemberCount:
            "INSERT INTO room_member_count VALUES (2, 1)"
        case .roomEncryption:
            """
            INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid,
                                         downgrade, rotation_period_ms, rotation_period_msgs) VALUES
              (1, 2, 5, 1, 'm.megolm.v1.aes-sha2', 1, 2, 3600000, 50), (2, 1, 1, 1, NULL, NULL, 1, NULL, NULL)
            """
        case .receipt:
            "INSERT INTO receipt VALUES (1, 2, 1, 'm.read', 1, -1, 2, 1700000001500, x'80', 1)"
        case .accountData:
            """
            INSERT INTO account_data VALUES
              (1, -1, 'm.direct', CAST('{}' AS BLOB), 1, 1), (2, 1, 'm.tag', CAST('{"tags":{}}' AS BLOB), 1, 1)
            """
        case .summaries:
            """
            INSERT INTO room_summary VALUES
              (1, CAST('Alpha' AS BLOB), 1, NULL, 1, 1, 2, 2, 2, NULL, NULL, 5, 2, 1700000001000, 1, CAST('[]' AS BLOB),
               NULL, NULL, 1),
              (2, CAST('Beta' AS BLOB), 1, NULL, 1, 2, 3, 2, 3, NULL, NULL, 2, 2, 1700000002000, 3,
               CAST('["m.favourite"]' AS BLOB), NULL, NULL, 2)
            """
        case .unread:
            "INSERT INTO room_unread VALUES (1, 1, -1, 2, 1, 0, 0, 1)"
        case .listEntries:
            """
            INSERT INTO room_list_entry (room_nid, section, sort_key, sidebar_order) VALUES
              (1, 3, x'0301', CAST(x'03' || (SELECT sidebar_name_key FROM room_sidebar_names WHERE room_nid = 1)
                                    || (SELECT room_id FROM room_ref WHERE room_nid = 1) AS BLOB)),
              (2, 2, x'0202', x'0202')
            """
        case .searchDoc:
            "INSERT INTO search_doc (doc_id, event_nid, room_nid, content_version, text) VALUES (4096, 1, 1, x'00', x'01')"
        case .searchTokens:
            "INSERT INTO search_fts (rowid, tokens) VALUES (4096, 'tokalpha tokroom1')"
        case .searchCoverage:
            "INSERT INTO search_coverage VALUES (1, 1, 0, 0, 0, 1, 1)"
        case .roomDirectory:
            "INSERT INTO room_directory_word VALUES ('Alpha', '#alpha:fixture.example', 'Topic', 'Alice')"
        case .intent:
            """
            INSERT INTO intent VALUES
              (x'000102030405060708090A0B0C0D0E0F', 'fixture.send', x'01', NULL, NULL, 1, 'transmit', 1, x'7B7D', 0,
               NULL, NULL, NULL, 1, x'00000000000000000000000000000001')
            """
        case .jobMark:
            "INSERT INTO job_mark VALUES ('fixtureJob', x'01', 2)"
        case .intentBound:
            """
            INSERT INTO intent_bound (intent_id, since_ms, waited_ms, boot, mono_ms, read_ms)
            VALUES (x'000102030405060708090A0B0C0D0E0F', 1794700800000, 600000, x'0F0E0D0C0B0A09080706050403020100', 5000000, 1794701400000)
            """
        }
    }
}

/// Moves the sample data job's cursor.
enum FixtureJobProgress: StoreStatement {
    /// After item 7 of 10.
    case advance

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        "UPDATE migration_job SET cursor = x'0000000000000007', processed = 7 WHERE job_id = 'fixture.pending'"
    }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}
