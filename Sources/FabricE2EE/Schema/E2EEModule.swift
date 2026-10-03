package import FabricStore

/// FabricE2EE's schema module `e2ee` of the account store (EI 1.5): the Olm account and its one-time and
/// fallback keys, Olm sessions, device lists and cross-signing, outbound and inbound Megolm sessions with
/// the key-distribution outbox, decryption results and the undecryptable index, key and secret requests,
/// verification flows, backup state, the identity-operation journal, history bundles and re-decryption
/// marks.
///
/// Identifiers are DC's interned integers (`*_nid`, backbone 8.5). Columns that hold crypto state or secrets
/// are DC sealed blobs (AES-GCM under the store's sealing key, associated data binding module, table, column
/// and row key, DC 2.4) whose plaintext is `CryptoStateCodec`'s per-row versioned encoding. Enum columns
/// hold the codes of `E2EECodes.swift` (and of the owning package's enum for tables whose repositories come
/// later); an unknown code reads as `corruptRow`, never as a default. `NULL` appears only where the Swift
/// side is an `Optional` whose absence is certain, and time columns are `ServerInstant` milliseconds (EI E9).
///
/// The DDL is EI 1.5's with one addition: `inbound_megolm.session_nid` is `AUTOINCREMENT`, because EI 1.5
/// requires it never to be reused (it keys `megolm_index_use`) and a plain rowid is reused after the row
/// with the largest value is deleted.
///
/// `AccountRuntime` (PN) registers it after FabricAccount's `account` module:
///
/// ```swift
/// let modules = try SchemaModuleSet.accountStore(
///     AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self] + notifyModules)
/// ```
package enum E2EEModule: SchemaModule {
    /// `e2ee`.
    package static let id = SchemaModuleID.e2ee
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of EI 1.5, module `e2ee`, in section order.
    package static let creation: [StaticString] =
        E2EETables.olm + E2EETables.devicesAndTrust + E2EETables.megolm + E2EETables.decryption
        + E2EETables.requestsAndVerification + E2EETables.backupAndJournal
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The `e2ee` module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricE2EE's tables of the account store (EI 1.5).
    package static let e2ee = SchemaModuleID("e2ee")
}

/// The DDL of module `e2ee`, one array per group of EI 1.5's tables, split across files by group.
enum E2EETables {}
