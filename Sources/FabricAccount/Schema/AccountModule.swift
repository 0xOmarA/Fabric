package import FabricStore

/// FabricAccount's schema module `account` of the account store (EI 1.5): the binding of the store to its
/// sealing key, Mac and boot session, the sealed credentials, and the device bootstrap checklist.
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
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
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
          refresh_state  INTEGER NOT NULL,   -- RefreshState
          refresh_due_at INTEGER,            -- ServerInstant ms: issue time plus half the lifetime
          expires_at     INTEGER,            -- ServerInstant ms: issue time plus the lifetime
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
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The `account` module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricAccount's tables of the account store (EI 1.5).
    package static let account = SchemaModuleID("account")
}
