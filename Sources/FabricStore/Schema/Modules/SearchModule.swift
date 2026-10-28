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
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The `sync` version FabricSearch's own statements over `event`, `event_effective`, `room_summary` and
    /// `room_member` were written against (DC 1.3).
    ///
    /// A `sync` migration must bump this value together with a review of those statements; a test fails while
    /// it differs from `SyncModule.currentVersion`, and `StatementPlanTests` re-prepares the statements against
    /// the migrated schema.
    package static let syncVersion = SchemaVersion.fourth
    /// The tables of DC 3.6.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE search_doc (
          doc_id          INTEGER PRIMARY KEY,
          event_nid       INTEGER NOT NULL UNIQUE,
          room_nid        INTEGER NOT NULL,
          content_version BLOB    NOT NULL,
          text            BLOB    NOT NULL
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
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}
