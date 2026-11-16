/// FabricSearch's schema module `search` (DC 3.6): the blind message index, its pending and coverage rows,
/// and the plaintext room and people directories.
///
/// Declared in FabricStore beside `SyncModule` so FabricSearch can register it without a FabricSync
/// dependency (DC 1.3). Only message text goes through the blind index (`search_fts`, whose rowid is
/// `search_doc.doc_id`); room and people names are already plaintext in room state and use FTS5's built-in
/// trigram and word tokenizers (D16).
package enum SearchModule: SchemaModule {
    /// `search`.
    package static let id = SchemaModuleID.search
    /// Version 2: version 1 with `search_doc.kind`, which records that a document is an `m.server_notice` message so
    /// a query hides it outside the server-notices room (DC 14.2, CR-W6-15).
    package static let currentVersion = SchemaVersion.second
    /// Every build reads version 2: a build of version 1 never selects the new column.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 2: a document a version 1 build writes takes the column's default, `message`, and
    /// is reclassified by the next rebuild, as every version 1 document is by the step's rebuild request.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The `sync` version FabricSearch's own statements over `event`, `event_effective`, `room_summary`,
    /// `room_member`, `room_encryption` and `account_data` (a room's `m.tag`, for the server-notices rule) were written
    /// against (DC 1.3).
    ///
    /// A `sync` migration must bump this value together with a review of those statements; a test fails while
    /// it differs from `SyncModule.currentVersion`, and `StatementPlanTests` re-prepares the statements against
    /// the migrated schema. Version 8 adds only the arrival journal's tables, version 9 only `refused_knock`, version 10
    /// only `unignored_user`, version 11 only `room_expected_encryption` and `room_creation_invitee`, and version 12
    /// only `room_member_by_fold`, `member_name_refold` and what `room_member.name_fold` holds, version 13 only two
    /// codes of `outgoing.kind`, and version 14 only two values of `outgoing.failure`, which FabricSearch never reads.
    package static let syncVersion = SchemaVersion.fourteenth
    /// The tables of DC 3.6.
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
            ],
            followUp: .schemaOnly)
    ]
}
