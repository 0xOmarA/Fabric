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
    /// Only a live event may authorize a message result. The old eviction
    /// table has had no writer in any released version.
    package static let currentVersion = SchemaVersion.fourth
    package static let minReaderBuild = BuildFloor.anyBuild
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The blind index and directories followed by the same search file tables a version 2 store adds.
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
    ] + versionThree

    /// Outbox and checkpoint state shared by creation and the v2 upgrade.
    private static let versionThree: [StaticString] = [
        // One row per search-file change this store's transaction committed and the search file's database file is not
        // known to hold yet (search engine options 4.4). Rows name the event and the conversation by their identifiers. A row is deleted only
        // once its `written_commit` is at or below the search file's checkpointed commit (`SearchStateKey`); a row found at
        // open is applied again (an upsert by version and a removal are idempotent), so a power cut is repaired from the
        // outbox, never answered with a rebuild. One row per event and one per removed conversation: a newer change
        // replaces the older.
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
        // The current key generation and salt, completion marker and last durable commit.
        """
        CREATE TABLE search_state (
          key   TEXT PRIMARY KEY,                -- SearchStateKey
          value ANY  NOT NULL                    -- INTEGER, or BLOB for a salt
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// Historical schema for upgrades passing through v3.
    private static let evictionTables: [StaticString] = [
        """
        CREATE TABLE search_kept (
          event_key       BLOB    PRIMARY KEY,
          room_nid        INTEGER NOT NULL,      -- the message's conversation (rooms are never evicted)
          content_version BLOB    NOT NULL,      -- the version search may show: content_version's first 16 bytes
          state           INTEGER NOT NULL       -- SearchKeptState: 1 current, 2 replaced (an edit of the evicted original)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX search_kept_room ON search_kept (room_nid)",
    ]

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
            ]),
        MigrationStep(from: .second, statements: versionThree + evictionTables),
        MigrationStep(from: .third, statements: ["DROP TABLE IF EXISTS search_kept"]),
    ]
}

/// The keys of the account store's `search_state` (search engine options 4.6); a missing key takes its default.
package enum SearchStateKey: String, Sendable, CaseIterable {
    /// The salt of the search file whose move finished, written only after that file's commit is checkpointed; a
    /// file with another salt (a replacement after damage or key renewal) or none is moved again,
    /// so no separate flag can outlive the file it was set for (search-spec-proposal.md#the-search-engine-contract 2). Default none.
    case moved
    /// The key generation the search file's pages are sealed under (DC 2.8.3), default 1.
    case generation
    /// The search file's salt: 16 random bytes drawn whenever a search file is created, so every file has its own
    /// key (DC 2.8.3; sealed-pages review, finding 8). No default: a missing salt means no search file yet.
    case salt
    /// The search file's `appliedCommit` as this store last saw it; compared with the file's own at every open, and a
    /// mismatch rebuilds the search file (sealed-pages review, finding 6).
    case appliedCommit
}

/// SQL owned by `SearchModule`.
package protocol SearchStatement: ModuleStatement where Owner == SearchModule {}
