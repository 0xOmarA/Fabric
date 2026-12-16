package import FabricStore

/// FabricAccount's schema module of `registry.sqlite` (EI 1.5, backbone 3.1): one row per account with its
/// lifecycle stage and access, the server logouts still owed after a local wipe, and a removed guest's leaves still owed
/// (EI 1.11, 1.36).
///
/// The registry is multi-writer and not fenced: the app and the agent both write it, each transition guarded by
/// `WHERE stage_seq = expected`. It evolves additively only (backbone 3.8): a later build adds tables, columns
/// with a `DEFAULT` that encodes an enum case, and stage codes; it never renames, drops or repurposes. Readers
/// decode an unknown stage as `AccountStage.unknown`, never as corruption, so an old agent that outlives an
/// update sees "not loadable by this build" (`agentOutdated`). PN's `device_preference` module lives in the same
/// file. `minWriterBuild` is raised only if an older writer's rows would be wrong.
package enum RegistryModule: SchemaModule {
    /// `registry`.
    package static let id = SchemaModuleID.accountRegistry
    /// Version 4: version 3 with `pending_server_logout.begun_at` and `server_logout_notice` (EI 1.11: a server sign-out
    /// that stopped trying, or could not try, is said until the person dismisses it). Version 3 added `account.sign_in`
    /// (DESIGN 3.24.2); version 2 added `account.access`, `account.replaces` and `pending_guest_leave` (EI 1.36).
    package static let currentVersion = SchemaVersion.fourth
    /// Every build reads version 3: an older build reads a guest's row as a member's, which is safe because it can open
    /// no store this release created (`schemaTooNew`, EI 1.36 "Older builds"), and does not read `sign_in`.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 4: an older build's member rows take the columns' defaults (`sign_in` 1, not recorded,
    /// which draws Change Password's Current Password as before), a guest's logout steps are stored under codes it
    /// decodes as unknown, a pending server logout it writes has no `begun_at` (this build counts its 30 days from its
    /// first failed attempt), and it never reads or writes `server_logout_notice`, so no floor is raised (EI 1.11, 1.36).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of EI 1.5 for `registry.sqlite`.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE account (
          account_key    TEXT    PRIMARY KEY,    -- AccountKey (backbone 3.1)
          user_id        TEXT    NOT NULL,
          device_id      TEXT    NOT NULL,
          homeserver     TEXT    NOT NULL,       -- validated base URL
          stage          INTEGER NOT NULL,       -- AccountStage code (EI 1.8)
          stage_detail   BLOB,                   -- encoded payload of the stage case
          stage_seq      INTEGER NOT NULL,       -- +1 per transition; every UPDATE is WHERE stage_seq = expected
          ordinal        INTEGER NOT NULL,       -- display order
          access         INTEGER NOT NULL DEFAULT 1, -- AccountAccess code (EI 1.36): 1 member, 2 guest
          replaces       TEXT,                   -- AccountKey of the guest this row replaces (EI 1.8); NULL otherwise
          sign_in        INTEGER NOT NULL DEFAULT 1 -- SignInMethod code (DESIGN 3.24.2): 1 not recorded, 2 password, 3 without
        ) STRICT
        """,
        """
        CREATE TABLE pending_server_logout (
          account_key    TEXT    PRIMARY KEY,
          homeserver     TEXT    NOT NULL,
          auth_api       INTEGER NOT NULL,
          attempts       INTEGER NOT NULL,
          last_failure   TEXT,                   -- FailureClass case name
          begun_at       INTEGER                 -- Mac clock ms of the sign-out; NULL in a row an older build wrote
        ) STRICT
        """,
        """
        CREATE TABLE server_logout_notice (
          account_key    TEXT    PRIMARY KEY,    -- the signed-out account's AccountKey
          user_id        TEXT    NOT NULL,
          kind           INTEGER NOT NULL        -- SignOutNoticeKind code: 1 gave up, 2 could not try, 3 not from this Mac
        ) STRICT
        """,
        """
        CREATE TABLE pending_guest_leave (
          account_key    TEXT    NOT NULL,       -- the removed guest's AccountKey
          room_id        TEXT    NOT NULL,       -- a room the guest's store held as joined or invited
          PRIMARY KEY (account_key, room_id)
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// Version 1 to 2: the guest columns of `account` (an existing row is a member, the column's default, and replaces
    /// nothing) and the empty `pending_guest_leave` table (EI 1.36). Version 2 to 3: `account.sign_in` (an existing row's
    /// method is not recorded, the column's default). Version 3 to 4: `pending_server_logout.begun_at` (NULL in an existing
    /// row) and the empty `server_logout_notice` table. Schema only.
    package static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first,
            statements: [
                "ALTER TABLE account ADD COLUMN access INTEGER NOT NULL DEFAULT 1",
                "ALTER TABLE account ADD COLUMN replaces TEXT",
                """
                CREATE TABLE pending_guest_leave (
                  account_key    TEXT    NOT NULL,
                  room_id        TEXT    NOT NULL,
                  PRIMARY KEY (account_key, room_id)
                ) STRICT, WITHOUT ROWID
                """,
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .second,
            statements: ["ALTER TABLE account ADD COLUMN sign_in INTEGER NOT NULL DEFAULT 1"],
            followUp: .schemaOnly),
        MigrationStep(
            from: .third,
            statements: [
                "ALTER TABLE pending_server_logout ADD COLUMN begun_at INTEGER",
                """
                CREATE TABLE server_logout_notice (
                  account_key    TEXT    PRIMARY KEY,
                  user_id        TEXT    NOT NULL,
                  kind           INTEGER NOT NULL
                ) STRICT
                """,
            ],
            followUp: .schemaOnly),
    ]
}

/// The registry module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricAccount's tables of `registry.sqlite` (EI 1.5).
    package static let accountRegistry = SchemaModuleID("registry")
}

/// The registry's module set, declared with the module.
extension SchemaModuleSet {
    /// The modules of `registry.sqlite` this target knows, its accounts and their stored locks (PN adds
    /// `device_preference` in its composition).
    package static var registry: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([RegistryModule.self, AccountLockModule.self])
        }
    }
}

/// SQL owned by `RegistryModule`.
package protocol RegistryStatement: ModuleStatement where Owner == RegistryModule {}
