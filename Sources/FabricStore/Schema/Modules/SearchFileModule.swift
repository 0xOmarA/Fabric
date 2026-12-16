/// The schema of the search file, `search.sqlite` beside the account store (search engine options 4.3): the search
/// record of every indexed message, the FTS5 index over Fabric's own tokens, the facts ranking reads (use of
/// conversations and people) and the recent searches.
///
/// Use facts are written when a conversation becomes the window's conversation (not a preview from search) and when a
/// person's profile or direct conversation opens. The name resolver's `SearchUseHistory` reads them four ways:
/// `openings(ofConversations:)` and `openings(ofPeople:)` are primary-key probes for a list of room or user IDs (an item
/// never opened has no row and is left out); `mostUsedConversations(limit:now:)` and `mostUsedPeople(limit:now:)` read
/// only the rows opened in the last 90 days through the `last_opened` index (older openings weigh 0 in Slack's bands) and
/// weigh them in Swift, since the weight depends on `now` and no index can order by it. Recent searches (O6, V4): one row
/// per distinct query text, newest first by `last_run`, at most five (the writer deletes the oldest beyond five);
/// removed by Clear, by removing one, by sign-out and by turning the setting off. The setting "Remember recent
/// searches" is not here: it lives in the account's settings, readable before and without the search file, because a
/// search file that is unreadable or being rebuilt must not turn remembering back on.
///
/// The file is opened only through the sealed-page file layer (`search-sealed-pages`), so every table holds its values
/// in clear inside a file whose pages are sealed; nothing here is a sealed column. Eviction of events never touches
/// `search_record`: a message stays findable after its event row is gone (part D's provisional decision of
/// 2026-11-16). Redaction, forgetting a conversation and sign-out remove rows.
///
/// `search_text` names the tokenizer `fabric`, which the FTS5 bridge registers on every connection that opens this
/// file before any statement touches the table; it puts a word's other spellings (its form, its accented spelling,
/// the parts of a compound, a number's other form) at the word's own position, so positions give closeness and the
/// matched spelling gives the grade (spec R4, R5).
package enum SearchFileModule: SchemaModule {
    /// `searchFile`.
    package static let id = SchemaModuleID.searchFile
    /// Version 1, created by the step that takes the account store's `search` module to version 3.
    package static let currentVersion = SchemaVersion.first
    /// Every build that knows the file reads it.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build that knows the file writes it.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of search engine options 4.3.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE search_record (
          doc_id          INTEGER PRIMARY KEY,   -- SearchDocKey: clamped time in ms << 16 | tie; search_text's rowid
          event_id        TEXT    NOT NULL UNIQUE,
          room_id         TEXT    NOT NULL,
          sender_id       TEXT    NOT NULL,
          thread_root_id  TEXT,                  -- present iff the message is in a thread
          kinds           INTEGER NOT NULL,      -- SearchMessageKinds
          content_version BLOB    NOT NULL,      -- event_effective.content_version indexed
          text            TEXT    NOT NULL,      -- effective plain text
          analysis        INTEGER NOT NULL       -- AnalyzerRevision.fabric that cut the text
        ) STRICT
        """,
        "CREATE INDEX search_record_room ON search_record (room_id, doc_id)",
        """
        CREATE VIRTUAL TABLE search_text USING fts5(
          t, f, content='', contentless_delete=1, detail=full, tokenize='fabric', prefix='3'
        )
        """,
        """
        CREATE TABLE search_meta (
          key   TEXT PRIMARY KEY,                -- SearchMetaKey
          value ANY  NOT NULL                    -- INTEGER (sealedWrites, appliedCommit, analyzer, built) or BLOB
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE use_conversation (
          room_id      TEXT PRIMARY KEY,
          last_sent_ms INTEGER,                  -- origin_server_ts of this person's last message there
          openings     BLOB NOT NULL,            -- OpeningTimes: up to ten local ms, newest first (R12)
          opened_days  BLOB NOT NULL,            -- OpeningDays: the distinct local days of the last 14 it was opened on (R7)
          last_opened  INTEGER                   -- local ms of the newest opening, NULL if never opened
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX use_conversation_recent ON use_conversation (last_opened) WHERE last_opened IS NOT NULL",
        """
        CREATE TABLE use_person (
          user_id         TEXT PRIMARY KEY,
          direct          INTEGER NOT NULL,      -- 1 when a direct conversation with them exists
          last_replied_ms INTEGER,               -- origin_server_ts of this person's last reply to them
          openings        BLOB NOT NULL,         -- OpeningTimes
          last_opened     INTEGER                -- local ms of the newest opening, NULL if never opened
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX use_person_recent ON use_person (last_opened) WHERE last_opened IS NOT NULL",
        """
        CREATE TABLE recent_search (
          text     TEXT    PRIMARY KEY,          -- the query as typed: the same text is kept once
          query    BLOB    NOT NULL,             -- the structured query, encoded
          last_run INTEGER NOT NULL              -- local ms of the last run; the writer keeps the newest five
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX recent_search_newest ON recent_search (last_run)",
        """
        CREATE TABLE move_conversation (
          room_id     TEXT    PRIMARY KEY,       -- a conversation of the store when the move started (its starting set):
                                                 -- one row each, all written in the move's first transaction on a new
                                                 -- file; a conversation with no row was first seen later, so is moved
          below_event INTEGER,                   -- the store's event number the walk continues below; at the start, one
                                                 -- past the newest event of the move's first snapshot (S0)
          to_move     INTEGER NOT NULL CHECK (to_move >= 0),            -- its walk events below that, counted at the start
          moved       INTEGER NOT NULL DEFAULT 0 CHECK (moved >= 0),    -- its walk events the batches handed over
          done        INTEGER NOT NULL DEFAULT 0 CHECK (done >= 0)      -- 0 until the walk found nothing below its position;
                                                 -- then the search_meta.moveBatch of the batch that found it, so the
                                                 -- store mirrors it once checkpointedMoveBatch reaches that batch
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []

    /// What every connection that attaches the search file as `search` sets on it, after the file layer's own
    /// settings (DC 2.8.11).
    ///
    /// `synchronous = NORMAL`: the store commits first and the search file never holds a commit the store lacks
    /// (DC 2.8.10), so a power cut can lose only recent search commits, which the outbox repairs (search engine
    /// options 4.4); `FULL` would add a flush to every commit for nothing the outbox does not already give.
    /// `cache_size = -32768` (32 MiB per connection): a beginning such as `who*` at a million messages reads about
    /// 10,000 pages, which missed the lab's 8 MiB cache (3,766 pages opened per run, 20 ms against 8.6 ms with them
    /// cached, search engine options 3.4); decrypted pages stay in memory while cached (DC 2.8.8).
    package static let attachedSettings: [String] = [
        "PRAGMA search.synchronous = NORMAL",
        "PRAGMA search.cache_size = -32768",
    ]

    /// What creating the search file runs, in this order, before `attachedCreation`, on a connection that has the new,
    /// empty file attached as `schemaName` (DC 2.8.1): a store connection, as the file layer's attachment creates it,
    /// or a scratch main database for a file made on its own; either way with `temp_store = MEMORY`, which
    /// `SearchFileAttachment.attach` requires of every connection, so no sort or temporary table of the file's plaintext
    /// reaches the disk. Every pragma names the schema: unqualified,
    /// `journal_mode` would switch every database of the connection, the account store's own log included (a crash
    /// would then lose the owner's data), and `page_size` and `auto_vacuum` would go to the store, not the file;
    /// `SearchFileAttachedTests` fails on a setting that does not name it. Between the page size and the journal, the
    /// file layer sets the 28 reserved bytes, a file control and not SQL. The journal is in memory while `auto_vacuum`
    /// is set and WAL is switched on, because with the default journal SQLite writes page 1 as a page record into
    /// `search.sqlite-journal`, which the layer refuses (*measured* by the layer's author). `auto_vacuum = INCREMENTAL`
    /// from creation: free pages go back in bounded chunks of `PRAGMA search.incremental_vacuum(n)`, and `VACUUM` is
    /// never run on the search file (its work database would be the whole file in plaintext on the heap; sealed-pages
    /// review, finding 7).
    package static let creationSettings: [String] = [
        "PRAGMA search.page_size = 4096",
        "PRAGMA search.journal_mode = MEMORY",
        "PRAGMA search.auto_vacuum = INCREMENTAL",
        "PRAGMA search.journal_mode = WAL",
    ]

    /// The schema name the search file is attached under.
    package static let schemaName = "search"

    /// `creation` for a connection that has the new file attached as `schemaName`: each table and index names the
    /// schema, so none can be created in the account store. `SearchFileAttachedTests` fails if a statement is left
    /// unqualified.
    package static var attachedCreation: [String] {
        creation.map { qualified("\($0)", after: ["CREATE VIRTUAL TABLE ", "CREATE TABLE ", "CREATE UNIQUE INDEX ", "CREATE INDEX "]) }
    }

    /// `statement` with `schemaName.` after the first of `heads` it begins with; unchanged when it begins with none,
    /// which the creation test refuses.
    private static func qualified(_ statement: String, after heads: [String]) -> String {
        guard let head = heads.first(where: statement.hasPrefix) else {
            return statement
        }
        return head + schemaName + "." + statement.dropFirst(head.count)
    }
}

extension SchemaModuleID {
    /// The search file's tables (search engine options 4.3).
    package static let searchFile = SchemaModuleID("searchFile")
}

extension SchemaModuleSet {
    /// The search file's modules of this build.
    package static var searchFile: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([SearchFileModule.self])
        }
    }
}

/// The keys of `search_meta` (search engine options 4.3).
package enum SearchMetaKey: String, Sendable, CaseIterable {
    /// The system build whose word forms the stored tokens hold; a different running build recomputes them (4.6).
    case formsBuild
    /// The `AnalyzerRevision.fabric` that cut the stored tokens; a newer revision re-analyses in the background.
    case analyzer
    /// The last account-store commit whose search-file changes this file holds (the outbox's check, 4.4); the account
    /// store keeps the value it last saw (`SearchStateKey.appliedCommit`) and a mismatch at open rebuilds.
    case appliedCommit
    /// Whether the move from the blind index has filled this file (4.6).
    case built
    /// The commit the search file's database file holds every change up to: `appliedCommit` as read just before a
    /// pass of the file's log that copied every frame, so durable even under `synchronous = NORMAL` (the checkpointer
    /// records it; the writer deletes outbox rows only up to it).
    case checkpointedCommit
    /// Sealed page writes under this file's key, an integer the background checkpointer adds the file layer's count
    /// to after each pass of the file's log (DC 2.8.4), so a kill loses at most one pass's writes; the layer is
    /// registered with it (`sealedBefore`) and changes the key at 2^31.
    case sealedWrites
    /// The move's batch count: each move batch raises it by one in its own transaction (search-spec-proposal.md#the-search-engine-contract).
    case moveBatch
    /// `moveBatch` as read just before a pass of the file's log that copied every frame (the checkpointer records it,
    /// never lowering it): a conversation whose `move_conversation.done` is at most this is durably moved, and only
    /// then does the store mirror it as moved.
    case checkpointedMoveBatch
}

/// SQL owned by `SearchFileModule`.
package protocol SearchFileStatement: ModuleStatement where Owner == SearchFileModule {}
