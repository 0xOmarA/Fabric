package import FabricStore

/// ES's account-store schema module `voip` (ES 1.6.3): the call records PN's ring decider reads and the index
/// of settling call events they are reduced from.
///
/// `call` is the table of ES 1.6.3 with two changes made during implementation: `level` records the invite's
/// normalised `version` (PN reads "normalised version" from `CallStateReader`, PN 5.3), and `answer_party` may
/// be `NULL` for an answer whose sender used version 0, which has no `party_id`; the `CHECK` keeps it `NULL`
/// whenever nobody answered. `call_event` holds one row per stored invite, answer, select_answer, reject and
/// hangup with the facts the reduction reads, so a settlement recomputes one call from its own rows (O(events of
/// the call), never O(room), backbone 2.3) and a redacted event can still name the call it used to settle.
/// Candidates, negotiations and stream metadata settle nothing and have no row.
///
/// `AccountRuntime` (PN) registers it after DC's and EI's modules (backbone 10.3).
package enum VoIPModule: SchemaModule {
    /// `voip`.
    package static let id = SchemaModuleID.voip
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of ES 1.6.3.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE call (
          room_nid          INTEGER NOT NULL,
          call_id           TEXT    NOT NULL,
          direction         INTEGER NOT NULL,     -- CallDirection: 1 incoming, 2 outgoing
          caller_nid        INTEGER NOT NULL,
          caller_party      TEXT,                 -- NULL only when the invite has no party_id (v0)
          invite_event_nid  INTEGER NOT NULL,
          invitee           INTEGER NOT NULL,     -- InviteeScope: 1 any member, 2 own user, 3 another user
          media             INTEGER NOT NULL,     -- CallMedia: 1 voice, 2 video
          lifetime_ms       INTEGER NOT NULL,
          origin_ts         INTEGER NOT NULL,
          age_ms            INTEGER,              -- clamped unsigned.age at receipt; NULL iff the server omitted it
          level             INTEGER NOT NULL,     -- CallProtocolLevel: 1 legacy (version 0), 2 current
          phase             INTEGER NOT NULL,     -- CallRecordPhase
          hangup_reason     TEXT,                 -- m.call.hangup reason (open set); NULL iff phase <> 4
          answer_origin     INTEGER NOT NULL,     -- AnswerOrigin: 1 none, 2 own user, 3 other user
          answer_party      TEXT,                 -- party of the selected (or first) answer; NULL if none or v0
          PRIMARY KEY (room_nid, call_id),
          CHECK ((phase = 4) = (hangup_reason IS NOT NULL)),
          CHECK (answer_origin <> 1 OR answer_party IS NULL)
        ) STRICT
        """,
        "CREATE UNIQUE INDEX call_by_invite ON call (invite_event_nid)",
        "CREATE INDEX call_by_phase ON call (phase, origin_ts)",
        """
        CREATE TABLE call_event (
          event_nid   INTEGER PRIMARY KEY,
          room_nid    INTEGER NOT NULL,
          call_id     TEXT    NOT NULL,
          kind        INTEGER NOT NULL,           -- CallEventKind: 1 invite, 2 answer, 3 select_answer, 4 reject, 5 hangup
          sender_nid  INTEGER NOT NULL,
          party       TEXT,                       -- party_id; NULL iff the event has none (v0)
          origin_ts   INTEGER NOT NULL,
          detail      TEXT,                       -- selected party (3) or hangup reason (5); NULL otherwise
          CHECK ((kind IN (3, 5)) = (detail IS NOT NULL))
        ) STRICT
        """,
        "CREATE INDEX call_event_by_call ON call_event (room_nid, call_id)",
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The module identifier of ES's call tables.
extension SchemaModuleID {
    /// ES's call tables (backbone 3.2's module list).
    package static let voip = SchemaModuleID("voip")
}

/// `call_event.kind`: which settling event a row records.
enum CallEventKind: Int64, PersistedCode, CaseIterable {
    /// `m.call.invite`.
    case invite = 1
    /// `m.call.answer`.
    case answer = 2
    /// `m.call.select_answer`.
    case selectAnswer = 3
    /// `m.call.reject`.
    case reject = 4
    /// `m.call.hangup`.
    case hangup = 5
}

/// `call.level`: the persisted `CallProtocolLevel`.
enum CallLevelCode: Int64, PersistedCode, CaseIterable {
    /// Version 0.
    case legacy = 1
    /// Version `"1"` and every other value.
    case current = 2
}

/// SQL owned by `VoIPModule`.
package protocol VoIPStatement: ModuleStatement where Owner == VoIPModule {}
