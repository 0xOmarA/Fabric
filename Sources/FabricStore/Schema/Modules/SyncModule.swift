/// FabricSync's schema module `sync` (DC 3.2 to 3.5): the sync position, rooms, state and membership, events,
/// timelines and gaps, receipts, account data, outgoing items, caches, and the outputs of DC's projections.
///
/// Declared in FabricStore rather than FabricSync because FabricSearch reads `sync` tables with statements of
/// its own and cannot import FabricSync (DC 1.3); `SearchModule.syncVersion` records the version those
/// statements were written against. `AccountRuntime` (PN) registers it with the other account-store modules
/// through FabricSync's `AccountSchema`.
///
/// All tables are `STRICT`. `NULL` appears only in columns whose Swift side is an `Optional` whose absence is
/// certain, and each such column is pinned by a `CHECK` to the enum column that decides it. The four `-1`
/// placeholders in composite primary keys (DC 3.5, DC 22 row 22.10) are pinned the same way and never leave
/// the repository layer. Codes of enum columns are the `PersistedCode` enums of `Schema/Codes/`.
package enum SyncModule: SchemaModule {
    /// `sync`.
    package static let id = SchemaModuleID.sync
    /// Version 20 adds a partial index for live call intake. Version 19 indexes the sidebar's display order.
    /// Version 18: version 17 with this Mac's own uses of emoji (`own_emoji_use`, DC 13.3): one sealed row listing, per
    /// emoji this Mac used, when it last used it and how many of its uses stayed on this Mac (text sent in a room that is
    /// encrypted, which never reaches the synced `m.recent_emoji`), so the picker's recents and frequents count them here
    /// and nowhere else.
    /// Version 17 adds the `outgoing.failure` reasons `keptUnencrypted` and `couldNotEncrypt` (DC 9.4).
    /// Version 16: version 15 with the index of a room's events by sender (`event_room_sender`), so the account's own newest
    /// message, a term of the read position, is one indexed read and where a conversation's unread messages start never
    /// walks them (R10); no table changes. Version 15: version 14 with what a redacted event's relation was (`redacted_relation`, DC 8.2): the type as sent of
    /// an `m.annotation`, `m.replace` or `m.reference` whose redaction stripped its `m.relates_to`, written in the
    /// transaction that applies the redaction, so the relations index leaves the event out from primary data alone (owner
    /// report R19: a removed encrypted reaction was drawn as a deleted message). Version 14: version 13 with every pending invitation or request named in `member_name_refold` once, so
    /// `MemberNameRefoldJob` computes its summary again after the first frame: an invitation stored by an older build
    /// takes the title and picture today's rules give it (a direct-chat invitation titled by its inviter, no picture from
    /// another server before Accept, hostile-input A6 and B18); no table changes. Version 13: version 12 whose `outgoing.kind` also holds a poll's response (12) and end (13), so a vote waiting to be
    /// sent shows as the poll's own vote and never as a message of its own (DC 12.1); no table changes. Version 12:
    /// version 11 with display names compared by their look-alike key (hostile-input A8):
    /// `room_member.name_fold` holds `DisplayNames.key` of the member's display name (it held a case and diacritic fold
    /// no statement read), indexed by room (`room_member_by_fold`) for the members whose names collide, and the rooms
    /// whose members still hold the old fold are named in `member_name_refold` until `MemberNameRefoldJob` writes them.
    /// Version 11: version 10 with the rooms this account expects encrypted before their `m.room.encryption` is seen
    /// (`room_expected_encryption`, `room_creation_invitee`, DC 9.4): a room it created with encryption in
    /// `initial_state` or was invited to with encryption in the stripped state, and the users the creation invited, so a
    /// sync answered while the server was still creating the room never confirms it unencrypted and a first message
    /// waits for the whole creation. Version 10: version 9 with the server time each user stopped being ignored at (`unignored_user`, DC 9.9), so a
    /// message they sent while ignored never notifies however it reaches the store later. Version 9: version 8 with the refusals of the account's requests to join (`refused_knock`, DC 9.1): a `leave`
    /// another user sent over the account's `knock`, recorded when the leave is applied, so a refusal whose event states
    /// no `unsigned.prev_content` still reads as one. Version 8 added agent access's arrival journal (`access_arrival`,
    /// `access_arrival_epoch`, AA 8.2, CR-W12-53 (1)). Version 7 added the index `event_member_key`, so the own-join term finds the user's own member events
    /// without reading the room's timeline (Law 11, DC 11.4). Version 6 added the indexes `room_summary_successor` and
    /// `timeline_gap_sequence`, so the room list finds the predecessors of a changed room and the unread counts the gaps
    /// of one sequence without reading a row per stored room (Law 11, DC 4.1, 11.4). Version 5 added the accepted third-party invitation tokens of each room
    /// (`accepted_invite_token`, DC 9.9). Version 4 added the status message of the user's presence choice (`presence_outbox.status`, DC 12.1).
    /// Version 3 added the rooms held after a removal or a ban (`held_room`), the index of user tags (`room_user_tag`),
    /// and the room-list sort key that carries the tag's `order` after the section (DC 10.5), whose rewrite
    /// `room_list_rekey` drives.
    package static let currentVersion = liveCallIndexVersion
    /// The sync version that indexes call candidates after a committed event.
    package static let liveCallIndexVersion = SchemaVersion.twentieth
    /// Version 19 adds a sidebar-specific index without changing existing repository cursors.
    package static let sidebarOrderVersion = SchemaVersion.nineteenth
    /// The version that adds the index of a room's events by sender (`event_room_sender`, R10): the one place its number
    /// is written. The number is given when the step lands (the lead's rule of 2026-11-18: the first of the branches that
    /// want the next `sync` version to land takes it); its step upgrades from the version before it, its fixture is
    /// `sync-v<number>.sqlite`, and the upgrade tests read it from here.
    package static let unreadIndexVersion = SchemaVersion.sixteenth
    /// The version that adds the sealed table of this Mac's own emoji uses.
    package static let ownEmojiVersion = SchemaVersion.eighteenth
    /// An older build never queries `own_emoji_use` and opens version 17 read only when it cannot decode the two reasons.
    /// Every build reads version 16 (it adds an index, `event_room_sender`, and changes no table), version 15 (an older build never queries `redacted_relation`), version 14 (it changes no table), version 13 (an older build opens it read only, since its version is newer, and reads a queued vote
    /// or poll end as a row it cannot decode only while one is queued), version 12 (an older build never reads `name_fold` or `member_name_refold`) and version 11 (an
    /// older build never queries `room_expected_encryption`, `room_creation_invitee` or
    /// `unignored_user`): an older build reads `room_list_entry` only in `sort_key` order, which version 3's
    /// layout keeps a total order, never queries the new tables, and reads `presence_outbox` by named columns.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build that knows version 15 writes it, and an older build's writes keep the index; every build that knows
    /// version 14 writes it; every build that knows version 13 writes that (an older build never queues a vote or a poll end); every build that
    /// knows version 12 writes that; an older build finds the newer version and only reads (an older
    /// writer would store the old fold beside the keys and compare names byte for byte again). Every build writes version 11: an older build records no expected encryption, so a room it creates is protected
    /// only once its encryption event is seen, as before; an older build records no unignore, so a message withheld while its sender was
    /// ignored and placed by that build later may notify as it did before; an older build records no refusal and never ends one, so a refusal it applies without
    /// `prev_content` reads as a plain leave, and a record it fails to end is read only while the room's own member event
    /// is still a leave another user sent that states no previous membership; an older build writes no arrival (agent
    /// access does not run in it), so a client
    /// reading the journal meets a gap it never resumes across, which the next epoch ends; an older build writing a 25-byte key beside 34-byte ones is overwritten by the
    /// next commit of the room under this build, keys of two layouts never compare equal, a presence choice an older
    /// build records leaves `status` as the user last set it, a token an older build does not record is recorded
    /// again by the next member event that carries it (every join's state block does), and SQLite keeps the indexes of
    /// versions 6 and 7 for any build's writes.
    /// Every build writes version 15: a redaction an older build applies records nothing, so the event it removes shows as
    /// removed, as it did before. Every build writes version 16 because SQLite maintains its index.
    /// Builds that know version 17 can write the two new not-sent reasons. Version 18 records this Mac's own emoji uses.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of DC 3.2 to 3.5, in section order.
    package static let creation: [StaticString] =
        SyncTables.positionAndRooms + SyncTables.eventsAndTimeline + SyncTables.localState + SyncTables.projections + versionEight + versionNine + versionTen
        + versionEleven + versionTwelve + versionFifteen + versionEighteen + sidebarOrderColumns + sidebarOrderIndex + liveCallIndex
    /// Version 1 to 2: the two guest tables, created empty (schema only; DC 9.10). Version 2 to 3: the held-room,
    /// user-tag and rekey tables; every stored sort key takes the new layout at once with "no order" after its section
    /// byte (so the list never mixes layouts and stays in activity order meanwhile), and every listed room is named in
    /// `room_list_rekey`, so `RoomListRekeyJob` writes its entry and user tags again with the tag's `order` in bounded
    /// chunks after the first frame (DC 2.6, 10.5). Version 3 to 4: `presence_outbox.status`, absent in every existing
    /// row (a choice made before it carried no status message; schema only, DC 12.1). Version 4 to 5:
    /// `accepted_invite_token`, filled from the stored member events that name a third-party invitation (their
    /// content and `unsigned.prev_content`), so an invitation accepted before the upgrade is not listed as pending
    /// (DC 9.9); the byte search keeps the step to one pass over `event` that parses only those events. Version 5 to 6:
    /// the two indexes, built from `room_summary` (one row per room) and `timeline_gap` (a few rows per room), whose rows
    /// they only index (schema only). Version 6 to 7: `event_member_key`, whose build reads every row of `event` once
    /// (about 3 SQLite steps per event): one statement SQLite cannot cut into chunks, run once per store, and the only
    /// statement of its step, so no other work of an upgrade grows with the events behind it (DC 17). Version 7 to 8:
    /// the arrival journal's tables, created empty (schema only: the journal starts with an account's first grant).
    /// Version 8 to 9: `refused_knock`, created empty (schema only: a refusal applied before it reads from its event's
    /// `prev_content` as before). Version 9 to 10: `unignored_user`, created empty (schema only: an unignore applied
    /// before it is not remembered). Version 10 to 11: the expected-encryption tables, created empty (schema only).
    /// Version 11 to 12: `room_member_by_fold` and `member_name_refold`, which names every room that holds members, so
    /// `MemberNameRefoldJob` writes each member's look-alike key and the room's names again after the first frame, a
    /// bounded number of rooms per chunk (DC 2.6); the index build reads `room_member` once. Version 12 to 13: nothing to
    /// run (schema only: the two new `outgoing.kind` codes are written only by a build that knows them). Version 13 to 14:
    /// every room of `room_invite` named in `member_name_refold`, whose job then summarises it again. Version 14 to 15:
    /// `redacted_relation`, created empty (schema only: a redaction applied before it records nothing, and its event shows
    /// as removed, as before). Version 15 to 16: `event_room_sender` indexes existing events. Version 16 to 17 adds no SQL.
    /// Version 17 to 18 creates `own_emoji_use` empty (schema only).
    /// Version 18 to 19 computes the sidebar order and indexes it. Version 19 to 20 indexes call candidates once.
    package static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first,
            statements: [
                """
                CREATE TABLE direct_held (
                  room_nid      INTEGER PRIMARY KEY,
                  inviter_nid   INTEGER NOT NULL,
                  held_commit   INTEGER NOT NULL
                ) STRICT
                """,
                """
                CREATE TABLE carried_from (
                  account_key   TEXT    PRIMARY KEY,
                  carried_commit INTEGER NOT NULL
                ) STRICT
                """,
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .second,
            statements: [
                """
                CREATE TABLE held_room (
                  room_nid      INTEGER PRIMARY KEY,
                  kind          INTEGER NOT NULL,         -- HeldKind
                  sender_nid    INTEGER NOT NULL,
                  reason        TEXT,                     -- present iff the membership event states a string reason
                  held_commit   INTEGER NOT NULL
                ) STRICT
                """,
                """
                CREATE TABLE room_user_tag (
                  tag_name   TEXT    NOT NULL,
                  room_nid   INTEGER NOT NULL,
                  sort_key   BLOB    NOT NULL,            -- the tag's order, activity and room (DC 10.5)
                  PRIMARY KEY (room_nid, tag_name)
                ) STRICT, WITHOUT ROWID
                """,
                "CREATE UNIQUE INDEX room_user_tag_order ON room_user_tag (tag_name, sort_key)",
                "CREATE TABLE room_list_rekey (room_nid INTEGER PRIMARY KEY) STRICT",
                """
                UPDATE room_list_entry
                SET sort_key = CAST(substr(sort_key, 1, 1) || x'010000000000000000' || substr(sort_key, 2) AS BLOB)
                WHERE length(sort_key) = 25
                """,
                "INSERT INTO room_list_rekey (room_nid) SELECT room_nid FROM room_list_entry",
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .third,
            statements: ["ALTER TABLE presence_outbox ADD COLUMN status TEXT"],
            followUp: .schemaOnly),
        MigrationStep(
            from: .fourth,
            statements: [
                """
                CREATE TABLE accepted_invite_token (
                  room_nid   INTEGER NOT NULL,
                  token      TEXT    NOT NULL,            -- third_party_invite.signed.token of a member event or its prev_content
                  PRIMARY KEY (room_nid, token)
                ) STRICT, WITHOUT ROWID
                """,
                """
                INSERT INTO accepted_invite_token (room_nid, token)
                SELECT room_nid, token FROM (
                  SELECT room_nid, json_extract(CAST(raw AS TEXT), '$.content.third_party_invite.signed.token') AS token
                  FROM event WHERE type = 'm.room.member' AND instr(raw, CAST('third_party_invite' AS BLOB)) > 0 AND json_valid(CAST(raw AS TEXT))
                  UNION
                  SELECT room_nid, json_extract(CAST(raw AS TEXT), '$.unsigned.prev_content.third_party_invite.signed.token') AS token
                  FROM event WHERE type = 'm.room.member' AND instr(raw, CAST('third_party_invite' AS BLOB)) > 0 AND json_valid(CAST(raw AS TEXT))
                ) WHERE typeof(token) = 'text'
                ON CONFLICT (room_nid, token) DO NOTHING
                """,
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .fifth,
            statements: [
                "CREATE INDEX room_summary_successor ON room_summary (successor_nid) WHERE successor_nid IS NOT NULL",
                "CREATE INDEX timeline_gap_sequence ON timeline_gap (sequence_id)",
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .sixth,
            statements: ["CREATE INDEX event_member_key ON event (room_nid, state_key) WHERE type = 'm.room.member'"],
            followUp: .schemaOnly),
        MigrationStep(from: .seventh, statements: versionEight, followUp: .schemaOnly),
        MigrationStep(from: .eighth, statements: versionNine, followUp: .schemaOnly),
        MigrationStep(from: .ninth, statements: versionTen, followUp: .schemaOnly),
        MigrationStep(from: .tenth, statements: versionEleven, followUp: .schemaOnly),
        MigrationStep(
            from: .eleventh, statements: versionTwelve + ["INSERT INTO member_name_refold (room_nid) SELECT DISTINCT room_nid FROM room_member"],
            followUp: .schemaOnly),
        MigrationStep(from: .twelfth, statements: [], followUp: .schemaOnly),
        MigrationStep(
            from: .thirteenth, statements: ["INSERT OR IGNORE INTO member_name_refold (room_nid) SELECT room_nid FROM room_invite"],
            followUp: .schemaOnly),
        MigrationStep(from: .fourteenth, statements: versionFifteen, followUp: .schemaOnly),
        MigrationStep(from: unreadIndexVersion.previous, statements: ["CREATE INDEX event_room_sender ON event (room_nid, sender_nid)"], followUp: .schemaOnly),
        MigrationStep(from: .sixteenth, statements: [], followUp: .schemaOnly),
        MigrationStep(from: ownEmojiVersion.previous, statements: versionEighteen, followUp: .schemaOnly),
        MigrationStep(
            from: sidebarOrderVersion.previous,
            statements: sidebarOrderColumns + [
                """
                UPDATE room_list_entry AS e
                SET sidebar_order = CASE
                  WHEN e.section IN (3, 5) OR EXISTS (SELECT 1 FROM held_room AS h WHERE h.room_nid = e.room_nid)
                  THEN coalesce(CAST(X'03' || (SELECT s.sidebar_name_key || r.room_id FROM room_sidebar_names AS s
                    JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE s.room_nid = e.room_nid) AS BLOB), e.sort_key)
                  ELSE e.sort_key
                END
                """
            ] + sidebarOrderIndex, followUp: .schemaOnly),
        MigrationStep(from: liveCallIndexVersion.previous, statements: liveCallIndex, followUp: .schemaOnly),
    ]

    /// Match LiveCallCandidatesQuery. A call cursor can stand still through an entire history import.
    /// Skip ordinary messages and pagination without advancing past an event waiting to be stored.
    private static let liveCallIndex: [StaticString] = [
        """
        CREATE INDEX event_live_call ON event (event_nid)
        WHERE first_arrival IN (1, 2)
          AND ((type >= 'm.call.' AND type < 'm.call/') OR type = 'm.room.encrypted' OR type = 'm.room.member')
        """
    ]

    /// Key material comes from the summary's name, without opening events or rendering rows. Titles sent by the server
    /// sort by name. Synthesized titles sort by the names they include, with an invariant fallback for unnamed rooms.
    private static let sidebarOrderColumns: [StaticString] = [
        """
        CREATE VIEW room_sidebar_names AS
        SELECT room_nid, tags, bump_commit, bump_ts, successor_nid,
          fabric_natural_name_key(CASE WHEN json_valid(CAST(display_name AS TEXT)) THEN
            coalesce(json_extract(CAST(display_name AS TEXT), '$.named'),
                     json_extract(CAST(display_name AS TEXT), '$.alias'),
                     json_extract(CAST(display_name AS TEXT), '$.heroes[0]') ||
                       coalesce(' ' || json_extract(CAST(display_name AS TEXT), '$.heroes[1]'), '') ||
                       coalesce(' ' || json_extract(CAST(display_name AS TEXT), '$.heroes[2]'), '') ||
                       coalesce(' ' || json_extract(CAST(display_name AS TEXT), '$.heroes[3]'), '') ||
                       coalesce(' ' || json_extract(CAST(display_name AS TEXT), '$.heroes[4]'), '') ||
                       coalesce(' ' || json_extract(CAST(display_name AS TEXT), '$.others'), ''),
                     'Empty room ' || json_extract(CAST(display_name AS TEXT), '$.empty[0]'),
                     CASE WHEN json_type(CAST(display_name AS TEXT), '$.empty') = 'array' THEN 'Empty room' END,
                     'Unnamed conversation')
            ELSE 'Unnamed conversation' END) AS sidebar_name_key
        FROM room_summary
        """,
        "ALTER TABLE room_list_entry ADD COLUMN sidebar_order BLOB NOT NULL DEFAULT X''",
    ]

    /// Indexes only room-list entries. An existing account fills its keys before building the index in the same step.
    private static let sidebarOrderIndex: [StaticString] = [
        "CREATE INDEX room_list_sidebar_order ON room_list_entry (sidebar_order)"
    ]

    /// What version 18 adds (DC 13.3, `OwnEmojiUses`): at most one row (`slot` 1), whose `uses` is the sealed list of this
    /// Mac's own uses of emoji, most recent first: per emoji the commit of its last use, whether that use stayed on this
    /// Mac, and how many of its uses did. Sealed like a message's text, since it says which emoji the account typed into
    /// encrypted conversations.
    private static let versionEighteen: [StaticString] = [
        "CREATE TABLE own_emoji_use (slot INTEGER PRIMARY KEY CHECK (slot = 1), uses BLOB NOT NULL) STRICT"
    ]

    /// What version 15 adds (DC 8.2, owner report R19): one row per redacted event that was an `m.annotation`, `m.replace`
    /// or `m.reference` when its redaction was applied, with that `rel_type` as sent. Nothing else of the relation is
    /// kept: not the event it named, no key, no content. It is primary data: the redacted bytes no longer say what the
    /// event was, so no rebuild could derive it; the relations index reads it.
    private static let versionFifteen: [StaticString] = [
        "CREATE TABLE redacted_relation (event_nid INTEGER PRIMARY KEY, raw_rel_type TEXT NOT NULL) STRICT"
    ]

    /// What version 12 adds (hostile-input A8): the index of members by look-alike key, which finds the members whose
    /// names collide with a changed one (covering: it holds the display name the read returns, so a room's members are
    /// never walked), and the rooms whose members' keys `MemberNameRefoldJob` has still to write.
    private static let versionTwelve: [StaticString] = [
        "CREATE INDEX room_member_by_fold ON room_member (room_nid, name_fold, membership, display_name)",
        "CREATE TABLE member_name_refold (room_nid INTEGER PRIMARY KEY) STRICT",
    ]

    /// What version 11 adds (DC 9.4, `ExpectedEncryption`): one row per room the account expects encrypted before its
    /// `m.room.encryption` is seen (`source`: `ExpectedEncryptionSource`), never removed, so no snapshot, gap fill, state
    /// reset or state endpoint ever confirms such a room unencrypted; and one row per user a room's creation invited,
    /// whose member event a first message into the room waits for, so its key is shared with them. A row's `source` is
    /// never read back as a code, only the row's presence, so a build that records the third source (`turnedOnHere`,
    /// 2026-11-16) writes no new format: an older build reading such a row holds the room as the newer one does.
    private static let versionEleven: [StaticString] = [
        "CREATE TABLE room_expected_encryption (room_nid INTEGER PRIMARY KEY, source INTEGER NOT NULL) STRICT",
        """
        CREATE TABLE room_creation_invitee (
          room_nid  INTEGER NOT NULL,
          user_nid  INTEGER NOT NULL,
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// What version 10 adds: one row per user the account stopped ignoring, with the server time of the sync response
    /// that brought the list without them (`before_ts`, milliseconds; the newest stored event's when the response had no
    /// `Date`): what they sent before it was withheld from the account, so whatever places it later (the live stream
    /// included) places old news, never presented (DC 9.9, `LedgerPass`). Removed when the user is ignored again.
    private static let versionTen: [StaticString] = [
        "CREATE TABLE unignored_user (user_nid INTEGER PRIMARY KEY, before_ts INTEGER NOT NULL) STRICT",
    ]

    /// What version 9 adds: the refusals of the account's requests to join (DC 9.1, `KnockRefusals`), one row per room
    /// whose own member event is a `leave` another user sent over the account's `knock`, ended by the room's next own
    /// membership transition.
    private static let versionNine: [StaticString] = [
        """
        CREATE TABLE refused_knock (
          room_nid        INTEGER PRIMARY KEY,
          refused_commit  INTEGER NOT NULL
        ) STRICT
        """,
    ]

    /// What version 8 adds: agent access's arrival journal (AA 8.2), one row per arrival of every source on one
    /// sequence, written only while the account has a grant, and its epoch, created empty (the journal starts with an
    /// account's first grant). A `[StaticString]` list, like every module's DDL, so the statement-plan check's source
    /// scan finds it.
    private static let versionEight: [StaticString] = [
        """
        CREATE TABLE access_arrival (
          seq           INTEGER PRIMARY KEY,      -- monotonic within an epoch; one sequence for every source
          source        INTEGER NOT NULL,         -- ArrivalSource
          type          TEXT    NOT NULL,         -- event type (the account-data or to-device type for those sources; '' for a gap)
          room_nid      INTEGER,                  -- absent for to-device and global account data
          event_nid     INTEGER,                  -- absent for an invite known only from stripped state, a gap, to-device, account data
          sender_nid    INTEGER,                  -- absent for account data and gaps
          state_key     TEXT,                     -- for state events
          ref_nid       INTEGER,                  -- to-device: the record its content went to, when one does
          settles_seq   INTEGER,                  -- settle rows: the row they settle
          flags         INTEGER NOT NULL,         -- ArrivalFlags
          arrived_ms    INTEGER NOT NULL,         -- the homeserver's time of the arrival as known (AA 8.2's 14-day bound)
          commit_seq    INTEGER NOT NULL,
          CHECK ((source = 3) = (settles_seq IS NOT NULL))
        ) STRICT
        """,
        "CREATE INDEX access_arrival_event ON access_arrival (event_nid) WHERE event_nid IS NOT NULL",
        "CREATE INDEX access_arrival_pending ON access_arrival (seq) WHERE (flags & 32) != 0",
        """
        CREATE TABLE access_arrival_epoch (
          id            INTEGER PRIMARY KEY CHECK (id = 1),
          epoch         BLOB    NOT NULL,         -- 16 random bytes; replaced when the journal restarts
          oldest_seq    INTEGER NOT NULL          -- the first sequence of the epoch; a cursor below it is expired
        ) STRICT
        """,
    ]
}

/// The DDL of module `sync`, one array per section of DC 3, split across files by section.
enum SyncTables {}
