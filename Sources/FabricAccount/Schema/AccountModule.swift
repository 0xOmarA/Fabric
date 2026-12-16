package import FabricStore

/// FabricAccount's schema module `account` of the account store (EI 1.5): the binding of the store to its
/// sealing key, Mac and boot session, the sealed credentials, the device bootstrap checklist, and the identity
/// session's sealed token and clear-text lookup consent per identity server (EI 1.37).
///
/// A store, its sealing key, its credentials and its Olm identity are one unit (Law 10), so these tables
/// live in the account store beside FabricE2EE's `e2ee` module and die with it. `AccountRuntime` (PN)
/// registers the module after DC's modules and before `e2ee`:
///
/// ```swift
/// let modules = try SchemaModuleSet.accountStore(
///     AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self] + notifyModules)
/// ```
///
/// Two targets write `identity_binding`: FabricAccount creates the row at login and reads it in the
/// custody check (EI 1.7); FabricE2EE's `CryptoState/` repositories advance `watermark` in every
/// transaction that advances outbound crypto state and the identity gate writes `boot_session` and `gate`.
/// Enum columns hold the codes of `AccountCodes.swift` and of FabricE2EE's `IdentityGateState`; an unknown
/// code reads as `corruptRow`, never as a default. Every time column is a `ServerInstant` in milliseconds
/// (EI E9).
///
/// One column departs from EI 1.5, as a change under backbone 10.5: `identity_binding.watermark_commit`
/// records the commit (`commit_seq` after it) of the transaction that last advanced `watermark`, `NULL`
/// exactly while the watermark is 0. The watermark advances once per transaction however many outbound
/// writes the transaction makes (EI 1.7), and a transaction can tell that it already advanced it only from a
/// value it wrote itself; the post-commit mirror (DC 15) can also tell from it whether a commit advanced the
/// watermark without comparing values.
package enum AccountModule: SchemaModule {
    /// `account`.
    package static let id = SchemaModuleID.account
    /// Version 4: version 3 whose `credentials.refresh_state` may hold `RefreshState.refused` (3), the refused refresh
    /// token's mark that a new owner reads, so the session ends with the cause the first owner saw (EI 1.10); an older
    /// build would read the code as a corrupt row, so it is refused the store instead. Version 3: version 2 with
    /// `identity_session` (EI 1.37). Version 2 added `credentials.access`,
    /// `identity_binding.gate_basis` and the `guest_upgrade` journal (EI 1.36). An older build fails `schemaTooNew` on a
    /// store of a newer version (backbone 3.8), so it never owns a guest or an identity token it does not know.
    package static let currentVersion = SchemaVersion.fourth
    /// Every build that knows version 4 reads it (the account store is fenced: an older build refuses a newer module).
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build that knows version 4 writes it.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of EI 1.5, module `account`.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE identity_binding (
          id               INTEGER PRIMARY KEY CHECK (id = 1),
          store_id         BLOB    NOT NULL,   -- equals store_meta.store_id; also embedded in the Keychain item
          user_nid         INTEGER NOT NULL,
          device_id        TEXT    NOT NULL,
          host_uuid        BLOB    NOT NULL,   -- gethostuuid() at creation (H1)
          key_check        BLOB    NOT NULL,   -- HMAC-SHA-256(sealing key, 'fabric.sealing.check' | store_id)
          watermark        INTEGER NOT NULL,   -- CustodyWatermark: +1 per transaction advancing outbound crypto
          watermark_commit INTEGER,            -- commit that last advanced watermark; NULL while it is 0
          boot_session     BLOB    NOT NULL,   -- kern.bootsessionuuid of the last boot-session change handled
          gate             INTEGER NOT NULL,   -- IdentityGateState: 1 pending, 2 confirmed
          device_since     INTEGER,            -- ServerInstant ms of the first committed sync batch
          created_build    INTEGER NOT NULL,
          gate_basis       INTEGER NOT NULL DEFAULT 1, -- GateBasis: 1 serverMarker, 2 localEvidence (EI 1.7, 1.36)
          CHECK ((watermark = 0) = (watermark_commit IS NULL))
        ) STRICT
        """,
        """
        CREATE TABLE credentials (
          id             INTEGER PRIMARY KEY CHECK (id = 1),
          generation     INTEGER NOT NULL,   -- CredentialGeneration: +1 when new tokens are stored
          auth_api       INTEGER NOT NULL,   -- AuthAPI
          access_token   BLOB    NOT NULL,   -- sealed AccessToken
          refresh_token  BLOB,               -- sealed RefreshToken; NULL when the server issued none
          oauth_session  BLOB,               -- sealed OAuthSession; NULL for legacy
          refresh_state  INTEGER NOT NULL,   -- RefreshState: 1 idle, 2 inFlight, 3 refused (version 4)
          refresh_due_at INTEGER,            -- ServerInstant ms: issue time plus half the lifetime
          expires_at     INTEGER,            -- ServerInstant ms: issue time plus the lifetime
          access         INTEGER NOT NULL DEFAULT 1, -- TokenAccess: 1 member, 2 guest; an unknown code reads as guest
          CHECK ((refresh_due_at IS NULL) = (expires_at IS NULL))
        ) STRICT
        """,
        """
        CREATE TABLE device_bootstrap (
          item       INTEGER PRIMARY KEY,    -- BootstrapItem
          state      INTEGER NOT NULL,       -- BootstrapState
          intent_id  BLOB                    -- intent driving the item; NULL when none is in flight
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE guest_upgrade (
          id         INTEGER PRIMARY KEY CHECK (id = 1),
          step       INTEGER NOT NULL,       -- GuestUpgradeStep: 1 requested, 2 credentialsCommitted, 3 answeredOnAnotherDevice
          device_id  TEXT,                   -- the other device of answeredOnAnotherDevice; NULL otherwise
          CHECK ((step = 3) = (device_id IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE identity_session (
          server     TEXT    PRIMARY KEY,    -- IdentityServerURL text
          token      BLOB,                   -- sealed IdentityAccessToken; NULL while Fabric holds none for the server
          unhashed   INTEGER NOT NULL DEFAULT 1 -- UnhashedLookupConsent: 1 notGiven, 2 given
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// Version 1 to 2: the token's access (an existing row is a member's, the column's default), the gate's basis (an
    /// existing gate was confirmed with the server marker, the default) and the empty upgrade journal (EI 1.36). Version
    /// 2 to 3: the empty identity session table (EI 1.37), so the first identity feature registers. Version 3 to 4: no
    /// statement; the version only marks that `refresh_state` may hold `refused`, which no existing row does. Schema only.
    package static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first,
            statements: [
                "ALTER TABLE identity_binding ADD COLUMN gate_basis INTEGER NOT NULL DEFAULT 1",
                "ALTER TABLE credentials ADD COLUMN access INTEGER NOT NULL DEFAULT 1",
                """
                CREATE TABLE guest_upgrade (
                  id         INTEGER PRIMARY KEY CHECK (id = 1),
                  step       INTEGER NOT NULL,
                  device_id  TEXT,
                  CHECK ((step = 3) = (device_id IS NOT NULL))
                ) STRICT
                """,
            ],
            followUp: .schemaOnly),
        MigrationStep(
            from: .second,
            statements: [
                """
                CREATE TABLE identity_session (
                  server     TEXT    PRIMARY KEY,
                  token      BLOB,
                  unhashed   INTEGER NOT NULL DEFAULT 1
                ) STRICT, WITHOUT ROWID
                """
            ],
            followUp: .schemaOnly),
        MigrationStep(from: .third, statements: [], followUp: .schemaOnly),
    ]
}

/// The `account` module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricAccount's tables of the account store (EI 1.5).
    package static let account = SchemaModuleID("account")
}

/// SQL owned by `AccountModule`.
package protocol AccountStatement: ModuleStatement where Owner == AccountModule {}
