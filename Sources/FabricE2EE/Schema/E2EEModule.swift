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
    /// Version 17: version 16 with `incoming_request.answer_batch` and the request states 5 `answering` and 6 `undelivered`
    /// (an answer to another own device's request counts as given only once it left).
    /// Version 16: version 15 whose history bundles keep their file (and so the key that opens it) sealed like every other
    /// secret, and discard it once the bundle is imported or expired (`pending_bundle.file_form`).
    /// Version 15: version 14 whose `backup_state.read_state` may be 4 (`unusable`: the server named a version whose
    /// `auth_data` does not decode, kept with its version and no auth data, the audit's Y-1), which a build that knows
    /// version 14 cannot read; no table changes.
    /// Version 14: version 13 with `wrong_listing` (the devices a user's server listed and Fabric refused, so they count
    /// among the devices that cannot read what is sent, EI 1.14) and `withheld_share.reason` code 7 (`listedWrongly`).
    /// Version 13: version 12 with `key_request.asks` and `key_request.asked_at` (how many times a request was asked again
    /// and when it was last asked or first seen settled, homeserver time, so the ask-again pace survives a relaunch, EI 1.22).
    /// Version 12: version 11 with the sharing policy `allDevices` (code 4), `key_share_by_user` and `share_catch_up` (a
    /// refused device that qualifies later gets the sessions it was refused from the first index refused, EI 1.18).
    /// Version 11: version 10 with `withheld_notice.sender_nid` and `withheld_notice.via` (the to-device sender of a
    /// withheld notice and whether the session's creating device sent it over its Olm channel; a notice counts only for
    /// the events of its sender, and the older notices, whose sender was not recorded, are dropped).
    /// Version 10: version 9 with `retired_outbound` (a replaced outbound session some device is still owed, kept until
    /// its owed shares are delivered, the audit's A-1). Version 9: version 8 whose identity-operation journal may hold an operation that ended `publicationUnconfirmed`
    /// (journal code 1015), which a build that knows version 8 cannot read; no table changes. Version 8: version 7 with `withheld_share.from_index` and `withheld_share.reason` (from which message each device
    /// was entitled to the key, and why it did not get it) and its rows for users whose device list had not arrived.
    /// Version 7 added `withheld_share` (every device an outbound session's key was withheld from, kept after
    /// rotation, so a sent message names the people whose devices cannot read it). Version 6 added `backup_keys_mark` (the
    /// etag and count of the backup's keys as the last version read saw them). Version 5 added `import_held_copy` (an imported key file's sessions whose owner is not known yet, sealed).
    /// Version 4 added `backup_held_copy` and `backup_fetch_asked` (the backup's copies of sessions whose owner is not
    /// known yet, and the sessions an on-demand fetch already asked for); version 3 added
    /// `sharing_policy_account` and `sharing_policy_room` (EI 1.18, A44); version 2 added `held_signature_refusal` and
    /// `retired_salvage` (PLAN W12.5).
    package static let currentVersion = SchemaVersion.seventeenth
    /// Every build that knows version 17 reads it (the account store is fenced: an older build fails `schemaTooNew`,
    /// opens the store read-only and waits for a newer build, backbone 3.8).
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build that knows version 17 writes it: no row of an earlier version changes meaning (backbone 3.8 raises the
    /// floor only for that).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of EI 1.5, module `e2ee`, in section order.
    package static let creation: [StaticString] =
        E2EETables.olm + E2EETables.devicesAndTrust + E2EETables.megolm + E2EETables.decryption
        + E2EETables.requestsAndVerification + E2EETables.backupAndJournal + E2EETables.salvageAndHeldSignatures
        + E2EETables.sharingPolicy + E2EETables.heldBackupCopies + E2EETables.heldImportCopies + E2EETables.backupKeysMark
        + E2EETables.withheldShares + E2EETables.withheldShareReasons + E2EETables.retiredOutbound + E2EETables.shareCatchUp
        + E2EETables.keyRequestAsks + E2EETables.wrongListings + E2EETables.sealedBundleFiles + E2EETables.incomingAnswers
    /// FabricAccount's `account`: EI reads and writes `identity_binding` (the custody watermark and gate, and
    /// `device_since` on the first sync batch that carries the server's time), so a store without it would fail there.
    package static let requires = [IdentityBindingStore.accountModule]
    /// Version 1 to 2: the two tables of the held-pin refusals and the salvage; version 2 to 3: the two tables of the
    /// sharing policy; each created empty (schema only). Version 3 to 4: the held backup copies' two tables, and the
    /// restore made to run again over the rooms it finished (`E2EETables.heldBackupCopiesStep`). Version 4 to 5: the held
    /// import copies' table, created empty. Version 5 to 6: the backup keys' mark, created empty (the next version read
    /// fills it, and the first mark is never taken for a change). Version 6 to 7: the withheld shares' table, created empty
    /// (a message sent before the upgrade names no one; one sent after names everyone its key was withheld from). Version 7
    /// to 8: the record's two columns, added with the defaults that mark a version 7 row (`from_index` 0, `reason` 0).
    /// Version 8 to 9: nothing to change; the step only marks a store that may hold the end code 1015.
    /// Version 9 to 10: the retired sessions' table, created empty (a session replaced before the upgrade had its owed
    /// rows deleted). Version 10 to 11: the withheld notices dropped (none recorded its sender) and their table rebuilt
    /// with `sender_nid` and `via`, and the events they labelled sent back to waiting for their key
    /// (`E2EETables.withheldNoticeFromSenderStep`). Version 11 to 12: the share index by user and the catch-up marks, created
    /// empty (a device refused before the upgrade is caught up once a pass marks its user). Version 12 to 13: the request's
    /// two columns, added with 0 asks and no time; the timer stamps such a row at its first pass, so a request from before
    /// the upgrade counts as asked at the first launch after it. Version 13 to 14: the wrongly listed devices' table, created
    /// empty (the next answered query of each user fills it; a message sent before names no such device). Version 14
    /// to 15: nothing to change; the step only marks a store that may hold read state 4.
    /// Version 15 to 16: `pending_bundle.file_form`, every row written before marked clear; the key of a bundle already imported or expired
    /// is discarded at once, and the owner's first transaction seals the rest (`PendingBundleStore.sealClearFiles`).
    /// Version 16 to 17: `incoming_request.answer_batch`, added empty; no earlier row is answering or undelivered.
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: E2EETables.salvageAndHeldSignatures, followUp: .schemaOnly),
        MigrationStep(from: .second, statements: E2EETables.sharingPolicy, followUp: .schemaOnly),
        MigrationStep(from: .third, statements: E2EETables.heldBackupCopiesStep, followUp: .schemaOnly),
        MigrationStep(from: .fourth, statements: E2EETables.heldImportCopies, followUp: .schemaOnly),
        MigrationStep(from: .fifth, statements: E2EETables.backupKeysMark, followUp: .schemaOnly),
        MigrationStep(from: .sixth, statements: E2EETables.withheldShares, followUp: .schemaOnly),
        MigrationStep(from: .seventh, statements: E2EETables.withheldShareReasons, followUp: .schemaOnly),
        MigrationStep(from: .eighth, statements: [], followUp: .schemaOnly),
        MigrationStep(from: .ninth, statements: E2EETables.retiredOutbound, followUp: .schemaOnly),
        MigrationStep(from: .tenth, statements: E2EETables.withheldNoticeFromSenderStep, followUp: .schemaOnly),
        MigrationStep(from: .eleventh, statements: E2EETables.shareCatchUp, followUp: .schemaOnly),
        MigrationStep(from: .twelfth, statements: E2EETables.keyRequestAsks, followUp: .schemaOnly),
        MigrationStep(from: .thirteenth, statements: E2EETables.wrongListings, followUp: .schemaOnly),
        MigrationStep(from: .fourteenth, statements: [], followUp: .schemaOnly),
        MigrationStep(from: .fifteenth, statements: E2EETables.sealedBundleFiles, followUp: .schemaOnly),
        MigrationStep(from: .sixteenth, statements: E2EETables.incomingAnswers, followUp: .schemaOnly),
    ]
}

/// The `e2ee` module's identifier, declared with the module.
extension SchemaModuleID {
    /// FabricE2EE's tables of the account store (EI 1.5).
    package static let e2ee = SchemaModuleID("e2ee")
}

/// The DDL of module `e2ee`, one array per group of EI 1.5's tables, split across files by group.
enum E2EETables {}

/// SQL owned by `E2EEModule`.
package protocol E2EEStatement: ModuleStatement where Owner == E2EEModule {}
