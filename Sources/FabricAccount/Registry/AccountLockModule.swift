package import FabricStore

/// FabricAccount's `account_lock` module of `registry.sqlite` (EI 1.5, 1.11; CR-W12-72): the lock the server last put on
/// each account (`M_USER_LOCKED`) with the server's reason, so the app's restriction board starts from it at launch and
/// a locked account's window shows locked from its first frame (DESIGN 3.20.6).
///
/// The process that owns the account writes it, either role (the registry is multi-writer): a lock when a request is
/// refused with `M_USER_LOCKED`, a removal when the lock is proven lifted or the account is found suspended instead.
/// Removing the account's registry row removes its lock in the same transaction. A suspension is never stored: its
/// parked intents are its durable record. The module lives beside the registry's own and evolves additively.
package enum AccountLockModule: SchemaModule {
    /// `account_lock`.
    package static let id = SchemaModuleID.accountLock
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// One row per locked account.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE account_lock (
          account_key  TEXT PRIMARY KEY,   -- AccountKey of a registry row
          reason       TEXT                -- the error's `error` text; NULL when the server gave none
        ) STRICT
        """
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricAccount's stored account locks in `registry.sqlite` (CR-W12-72).
    package static let accountLock = SchemaModuleID("account_lock")
}
