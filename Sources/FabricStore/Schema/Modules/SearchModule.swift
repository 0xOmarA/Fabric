internal import CryptoKit
package import FabricCore
/// FabricSearch's schema module `search` (DC 3.6): the blind message index, its pending and coverage rows,
/// the plaintext room and people directories, and from version 3 the account store's side of the search file
/// (`SearchFileModule`): the outbox that redoes a search-file commit lost in a crash, and the state of the move from
/// the blind index to the search file (search engine options 4.3, 4.4, 4.6).
///
/// Declared in FabricStore beside `SyncModule` so FabricSearch can register it without a FabricSync
/// dependency (DC 1.3). Only message text goes through the blind index (`search_fts`, whose rowid is
/// `search_doc.doc_id`); room and people names are already plaintext in room state and use FTS5's built-in
/// trigram and word tokenizers (D16).
package enum SearchModule: SchemaModule {
    /// `search`.
    package static let id = SchemaModuleID.search
    /// Version 3: version 2 with `search_outbox` and `search_state`, the account store's side of the search file
    /// (search engine options 4.3). The blind tables stay until the search file answers; version 4 drops them.
    package static let currentVersion = SchemaVersion.third
    /// Every build reads version 3: a build of version 2 never reads the new tables, and the blind index it reads is
    /// still written while the search file is built.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 3: a version 2 build writes the blind index only and leaves no outbox row, so the
    /// search file misses its messages until the next build's move compares the two (search engine options 4.6).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The `sync` version FabricSearch's own statements over `event`, `event_effective`, `room_summary`,
    /// `room_member`, `room_encryption` and `account_data` (a room's `m.tag`, for the server-notices rule) were written
    /// against (DC 1.3).
    ///
    /// A `sync` migration must bump this value together with a review of those statements; a test fails while
    /// it differs from `SyncModule.currentVersion`, and `StatementPlanTests` re-prepares the statements against
    /// the migrated schema. Version 8 adds only the arrival journal's tables, version 9 only `refused_knock`, version 10
    /// only `unignored_user`, version 11 only `room_expected_encryption` and `room_creation_invitee`, version 12
    /// only `room_member_by_fold`, `member_name_refold` and what `room_member.name_fold` holds, version 13 only two
    /// codes of `outgoing.kind`, and version 14 only rows of `member_name_refold`, which FabricSearch never reads.
    package static let syncVersion = SchemaVersion.fourteenth
    /// The tables of DC 3.6. Version 3's tables are written out here as literals as well as in the step's named
    /// statements below, because the statement-plan probe builds its schema from literal DDL only; the fixture test
    /// (`everyFixtureSchemaEqualsItsModulesDDL`) fails if the two ever differ.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE search_doc (
          doc_id          INTEGER PRIMARY KEY,
          event_nid       INTEGER NOT NULL UNIQUE,
          room_nid        INTEGER NOT NULL,
          content_version BLOB    NOT NULL,
          text            BLOB    NOT NULL,
          kind            INTEGER NOT NULL DEFAULT 1    -- SearchDocumentKind
        ) STRICT
        """,
        "CREATE INDEX search_doc_room ON search_doc (room_nid, doc_id)",
        """
        CREATE VIRTUAL TABLE search_fts USING fts5(
          tokens, content='', contentless_delete=1, detail=none, tokenize='ascii'
        )
        """,
        """
        CREATE TABLE search_pending (
          event_nid   INTEGER PRIMARY KEY,
          reason      INTEGER NOT NULL,           -- PendingReason
          attempts    INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE search_coverage (
          room_nid           INTEGER PRIMARY KEY,
          indexed            INTEGER NOT NULL,
          pending            INTEGER NOT NULL,
          undecryptable      INTEGER NOT NULL,
          unindexable        INTEGER NOT NULL,
          reaches_start      INTEGER NOT NULL,    -- HistoryReach
          updated_commit     INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE VIRTUAL TABLE room_directory_tri USING fts5(
          name, alias, topic, members, tokenize='trigram remove_diacritics 1'
        )
        """,
        """
        CREATE VIRTUAL TABLE room_directory_word USING fts5(
          name, alias, topic, members, tokenize='unicode61 remove_diacritics 2', prefix='1 2'
        )
        """,
        """
        CREATE VIRTUAL TABLE people_tri USING fts5(
          display_name, user_id, tokenize='trigram remove_diacritics 1'
        )
        """,
        """
        CREATE VIRTUAL TABLE people_word USING fts5(
          display_name, user_id, tokenize='unicode61 remove_diacritics 2', prefix='1 2'
        )
        """,
        """
        CREATE TABLE search_outbox (
          seq             INTEGER PRIMARY KEY,   -- order of writing
          change          INTEGER NOT NULL,      -- SearchOutboxChange: 1 upsert, 2 removal, 3 conversation removal
          event_id        TEXT,                  -- the message (1, 2); NULL for a conversation removal
          room_id         TEXT    NOT NULL,      -- the message's conversation, or the conversation removed (3)
          content_version BLOB    NOT NULL,      -- the version written; empty for a removal
          written_commit  INTEGER NOT NULL,      -- the store commit that wrote the change
          CHECK ((change = 3) = (event_id IS NULL))
        ) STRICT
        """,
        "CREATE UNIQUE INDEX search_outbox_event ON search_outbox (event_id) WHERE event_id IS NOT NULL",
        "CREATE UNIQUE INDEX search_outbox_room ON search_outbox (room_id) WHERE change = 3",
        "CREATE INDEX search_outbox_commit ON search_outbox (written_commit)",
        """
        CREATE TABLE search_state (
          key   TEXT PRIMARY KEY,                -- SearchStateKey
          value ANY  NOT NULL                    -- INTEGER, or BLOB for a salt
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE search_kept (
          event_key       BLOB    PRIMARY KEY,   -- keptKey(of: event ID): SHA-256, first 16 bytes
          room_nid        INTEGER NOT NULL,      -- the message's conversation (rooms are never evicted)
          content_version BLOB    NOT NULL,      -- the version search may show: content_version's first 16 bytes
          state           INTEGER NOT NULL       -- SearchKeptState: 1 current, 2 replaced (an edit of the evicted original)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX search_kept_room ON search_kept (room_nid)",
    ]

    /// The tables version 3 adds (their indexes go with them), for tooling that must tell a version 2 store from a
    /// version 3 one.
    package static let versionThreeTables = ["search_outbox", "search_state", "search_kept"]

    /// One row per search-file change this store's transaction committed and the search file's database file is not
    /// known to hold yet (search engine options 4.4). Rows name the event and the conversation by their identifiers, not
    /// by interned numbers, so a change still resolves after eviction dropped the event's number. A row is deleted only
    /// once its `written_commit` is at or below the search file's checkpointed commit (`SearchStateKey`); a row found at
    /// open is applied again (an upsert by version and a removal are idempotent), so a power cut is repaired from the
    /// outbox, never answered with a rebuild. One row per event and one per removed conversation: a newer change
    /// replaces the older.
    static let searchOutbox: StaticString = """
        CREATE TABLE search_outbox (
          seq             INTEGER PRIMARY KEY,   -- order of writing
          change          INTEGER NOT NULL,      -- SearchOutboxChange: 1 upsert, 2 removal, 3 conversation removal
          event_id        TEXT,                  -- the message (1, 2); NULL for a conversation removal
          room_id         TEXT    NOT NULL,      -- the message's conversation, or the conversation removed (3)
          content_version BLOB    NOT NULL,      -- the version written; empty for a removal
          written_commit  INTEGER NOT NULL,      -- the store commit that wrote the change
          CHECK ((change = 3) = (event_id IS NULL))
        ) STRICT
        """

    /// One outbox row per event.
    static let searchOutboxEvent: StaticString =
        "CREATE UNIQUE INDEX search_outbox_event ON search_outbox (event_id) WHERE event_id IS NOT NULL"

    /// One outbox row per removed conversation.
    static let searchOutboxRoom: StaticString =
        "CREATE UNIQUE INDEX search_outbox_room ON search_outbox (room_id) WHERE change = 3"

    /// The outbox rows up to a checkpointed commit, for their deletion.
    static let searchOutboxCommit: StaticString = "CREATE INDEX search_outbox_commit ON search_outbox (written_commit)"

    /// The store's own word on a searchable message whose event row is gone (evicted, or history stored without its
    /// event), so the store stays the authority for every search result (the lead's decision C, 2026-11-17; DC 3.6
    /// "search_kept"). A message whose event row the store holds is vouched for by that row and has no row here. Keyed
    /// by the first 16 bytes of SHA-256 of the event ID (`SearchModule.keptKey(of:)`), so no row pins an interned
    /// number that eviction would otherwise free.
    static let searchKept: StaticString = """
        CREATE TABLE search_kept (
          event_key       BLOB    PRIMARY KEY,   -- keptKey(of: event ID): SHA-256, first 16 bytes
          room_nid        INTEGER NOT NULL,      -- the message's conversation (rooms are never evicted)
          content_version BLOB    NOT NULL,      -- the version search may show: content_version's first 16 bytes
          state           INTEGER NOT NULL       -- SearchKeptState: 1 current, 2 replaced (an edit of the evicted original)
        ) STRICT, WITHOUT ROWID
        """

    /// The kept rows of one conversation, deleted together when it is forgotten or can no longer be read.
    static let searchKeptRoom: StaticString = "CREATE INDEX search_kept_room ON search_kept (room_nid)"

    /// The search file as the account store sees it, one row per key (`SearchStateKey`; a missing key takes its
    /// default): which index answers during the move (search engine options 4.6), the search file's key generation and
    /// salt with the pending and the previous ones (DC 2.8.3, 2.8.9), and the search file's last applied commit as this
    /// store saw it, compared with the file's own at every open (a mismatch rebuilds; sealed-pages review, finding 6).
    /// `value` is an integer, or the 16 bytes of a salt.
    static let searchState: StaticString = """
        CREATE TABLE search_state (
          key   TEXT PRIMARY KEY,                -- SearchStateKey
          value ANY  NOT NULL                    -- INTEGER, or BLOB for a salt
        ) STRICT, WITHOUT ROWID
        """
    /// Version 1 to 2: `search_doc.kind`, every existing document taking `message`, and a request for the message
    /// index's rebuild (the `searchVerification` job's mark `rebuild(messageIndex)`, item `0x02`), which classifies
    /// every stored event again so the server notices among them get their kind (DC 14.2, 14.8; CR-W6-15). Both
    /// statements are constant time, so the step stays within backbone 3.8's budget on any store.
    package static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first,
            statements: [
                "ALTER TABLE search_doc ADD COLUMN kind INTEGER NOT NULL DEFAULT 1",
                "INSERT OR IGNORE INTO job_mark (job, item, priority) VALUES ('searchVerification', x'02', 0)",
            ],
            followUp: .schemaOnly),
        // Version 2 to 3: the outbox, the move's state and the kept facts, all empty, so the step is constant time
        // (backbone 3.8); messages evicted before it have no record in a search file yet, so nothing is owed to them.
        // The search file itself is created when the account store opens at version 3 and the file is missing.
        MigrationStep(
            from: .second,
            statements: [
                searchOutbox, searchOutboxEvent, searchOutboxRoom, searchOutboxCommit, searchState, searchKept, searchKeptRoom,
            ],
            followUp: .schemaOnly),
    ]
}

extension SearchModule {
    /// The key of an event's `search_kept` row: the first 16 bytes of SHA-256 of its event ID's UTF-8 bytes. The ID
    /// itself would cost about 44 bytes a row; 128 bits leave a collision out of reach at any number of messages.
    package static func keptKey(of event: EventId) -> [UInt8] {
        Array(SHA256.hash(data: Array(event.rawValue.utf8)).prefix(16))
    }

    /// A content version as `search_kept` stores it: its first 16 bytes.
    package static func keptVersion(_ contentVersion: [UInt8]) -> [UInt8] {
        Array(contentVersion.prefix(16))
    }
}

/// What a `search_kept` row says (`search_kept.state`).
package enum SearchKeptState: Int64, Sendable, Hashable {
    /// The message may be shown at `content_version`.
    case current = 1
    /// An edit of the evicted original arrived: `content_version` is the edit's, and a record at another version is
    /// not shown until the writer indexes the edit's text.
    case replaced = 2
    /// Eviction took the message past the budget's allowance (`CompactionPolicy.waitAllowancePercent`) before the
    /// search file held its record: no record cites it, so nothing is shown through it, and the conversation's search
    /// coverage counts it as history search cannot reach (`SearchKeptRows.unreachableCount`) until a page brings the
    /// message back, which deletes the row.
    case notInFile = 3
}

/// The keys of the account store's `search_state` (search engine options 4.6); a missing key takes its default.
package enum SearchStateKey: String, Sendable, CaseIterable {
    /// Which index answers queries: `SearchIndexGeneration`, default `blind`.
    case answering
    /// How far the move has filled the search file: the smallest document key copied, default none. A mirror: the
    /// move's own cursor is written in the search file's transaction with the batch it covers (search-spec-proposal.md#the-search-engine-contract 2).
    case buildCursor
    /// The salt of the search file whose move finished, written only after that file's commit is checkpointed; a
    /// file with another salt (a new file after damage, or after a key change's new file) or none is moved again,
    /// so no separate flag can outlive the file it was set for (search-spec-proposal.md#the-search-engine-contract 2). Default none.
    case moved
    /// The key generation the search file's pages are sealed under (DC 2.8.3), default 1.
    case generation
    /// The search file's salt: 16 random bytes drawn whenever a search file is created, so every file has its own
    /// key (DC 2.8.3; sealed-pages review, finding 8). No default: a missing salt means no search file yet.
    case salt
    /// The generation a key change is building the next file under (DC 2.8.9 step 2), default none.
    case pendingGeneration
    /// The salt of the file a key change is building, default none.
    case pendingSalt
    /// The generation before the last completed key change, default none: on open the owner tries the stored, the
    /// pending and the previous key against `search.sqlite` and `search.sqlite.next` (DC 2.8.9).
    case previousGeneration
    /// The salt before the last completed key change, default none.
    case previousSalt
    /// The search file's `appliedCommit` as this store last saw it; compared with the file's own at every open, and a
    /// mismatch rebuilds the search file (sealed-pages review, finding 6).
    case appliedCommit
}

/// The keys of the account store's `search_state` (search engine options 4.6); a missing key takes its default.
package enum SearchStateKey: String, Sendable, CaseIterable {
    /// Which index answers queries: `SearchIndexGeneration`, default `blind`.
    case answering
    /// How far the move has filled the search file: the smallest document key copied, default none. A mirror: the
    /// move's own cursor is written in the search file's transaction with the batch it covers (search-spec-proposal.md#the-search-engine-contract 2).
    case buildCursor
    /// The salt of the search file whose move finished, written only after that file's commit is checkpointed; a
    /// file with another salt (a new file after damage, or after a key change's new file) or none is moved again,
    /// so no separate flag can outlive the file it was set for (search-spec-proposal.md#the-search-engine-contract 2). Default none.
    case moved
    /// The key generation the search file's pages are sealed under (DC 2.8.3), default 1.
    case generation
    /// The search file's salt: 16 random bytes drawn whenever a search file is created, so every file has its own
    /// key (DC 2.8.3; sealed-pages review, finding 8). No default: a missing salt means no search file yet.
    case salt
    /// The generation a key change is building the next file under (DC 2.8.9 step 2), default none.
    case pendingGeneration
    /// The salt of the file a key change is building, default none.
    case pendingSalt
    /// The generation before the last completed key change, default none: on open the owner tries the stored, the
    /// pending and the previous key against `search.sqlite` and `search.sqlite.next` (DC 2.8.9).
    case previousGeneration
    /// The salt before the last completed key change, default none.
    case previousSalt
    /// The search file's `appliedCommit` as this store last saw it; compared with the file's own at every open, and a
    /// mismatch rebuilds the search file (sealed-pages review, finding 6).
    case appliedCommit
}
