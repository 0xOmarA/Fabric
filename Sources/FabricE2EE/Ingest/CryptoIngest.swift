package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Crypto effects of one sync batch, applied inside its fenced transaction (EI 1.16; backbone 2.2 steps 2,
/// 3 and 5).
///
/// It never awaits the network (C40): anything that needs a request becomes an intent in the same
/// transaction (device-list queries, key uploads, channel repairs, key requests). A batch is idempotent:
/// re-applying it after a crash before commit starts from the old state, a re-delivered to-device message is
/// filtered by `olm_seen`, and every write is a keyed upsert. Room keys, forwards and withheld notices go through
/// the decryption service, which also decrypts the room events of step 5 (`decryptRoomEvents`) and the waiting
/// events of every key step 2 delivered.
///
/// ```swift
/// let ingest = CryptoIngest(device: own, creator: IntentCreator(kinds: registry), sources: sources)
/// let summary = try ingest.applyToDevice(head.toDevice, context: context, in: &txn)   // step 2
/// try ingest.applyKeyMetadata(head.keyMetadata, context: context, in: &txn)          // step 3
/// try ingest.applyAccountData(head.accountData, in: &txn)                             // step 4, m.key_backup
/// try ingest.applyMembershipChanges(changes, room: room, in: &txn)                   // step 5, per room
/// let decrypted = try ingest.decryptRoomEvents(refs, room: room, prepared: prepared, in: &txn)
/// ```
package struct CryptoIngest: Sendable {
    /// To-device events of this many or more mean the server's backlog may not be drained (EI 1.13).
    package static let drainedBatchLimit = 100

    /// This device.
    let device: OwnDevice
    /// Device-list tracking.
    let tracker: DeviceTracker
    /// One-time and fallback key maintenance.
    let keys: KeyMaintenance
    /// Olm channel repair.
    let repair: ChannelRepair
    /// Handlers of further to-device event types, by type.
    let consumers: [String: any ToDeviceConsumer]
    /// Decryption of room events, the inbound session merge and late keys; DC's prepare stage, redaction step
    /// and eviction chunk call it directly (`preDecrypt`, `eventRedacted`, `eventsEvicted`).
    package let decryption: DecryptionService

    /// Whether `m.key_backup` sets the backup preference (`applyAccountData`).
    let keyBackup: KeyBackupPreferenceIngest
    /// Where every to-device event outside the key-material list is recorded (agent access 8.2's journal).
    let arrivals: any ToDeviceArrivalSink
    /// Creates the late-share completions of the refused devices caught up once per batch.
    let creator: IntentCreator
    /// The catch-up of refused devices that qualify now, a bounded number of sessions per batch (EI 1.18).
    let catchUp = ShareCatchUp()
    /// The account's homeserver clock, which times the expiry of superseded fallback keys when the sync's answer carried
    /// no readable `Date`; none in a harness of one subsystem.
    let clock: (any HomeserverClock)?

    /// Ingest for `device`, creating intents through `creator` (whose registry also holds `RequestKeyKind`),
    /// reading other subsystems through `sources`, and handing the event types of `consumers` to them (the first
    /// consumer of a type wins). `m.key_backup` is only stored: a composition without the backup jobs (a guest's, or a
    /// harness of one subsystem) passes nothing to apply it to.
    package init(
        device: OwnDevice, creator: IntentCreator, sources: DecryptionSources, consumers: [any ToDeviceConsumer] = []
    ) {
        self.init(device: device, creator: creator, sources: sources, consumers: consumers, keyBackup: .ignored)
    }

    /// Ingest as above that applies `m.key_backup` as `keyBackup` says (a member owner's composition), whose decryption
    /// decrypts at most `inlineBudget` waiting events inline per transaction: `standard` in every composition, lowered
    /// by a test so that a handful of events crosses the budget (CR-W13-111). Its decryption asks for keys as `requests`
    /// says: an owner passes its access's policy, so the events a guest's sync brings open no key request (EI 1.22,
    /// 1.36), exactly as its own decryption service's do.
    package init(
        device: OwnDevice, creator: IntentCreator, sources: DecryptionSources, consumers: [any ToDeviceConsumer],
        keyBackup: KeyBackupPreferenceIngest, arrivals: any ToDeviceArrivalSink = NoToDeviceArrivals(),
        inlineBudget: DecryptionBudget = .standard, requests: KeyRequestPolicy = .ownDevices, clock: (any HomeserverClock)? = nil
    ) {
        self.clock = clock
        self.keyBackup = keyBackup
        self.arrivals = arrivals
        self.device = device
        self.creator = creator
        tracker = DeviceTracker(creator: creator)
        keys = KeyMaintenance(creator: creator)
        repair = ChannelRepair(creator: creator)
        decryption = DecryptionService(device: device, creator: creator, sources: sources, requests: requests, inlineBudget: inlineBudget)
        self.consumers = consumers.reduce(into: [:]) { table, consumer in
            consumer.eventTypes.forEach { type in table[type] = table[type] ?? consumer }
        }
    }

    /// Step 3: device-list changes and the continuity they depend on, the fallback report, one-time key counts,
    /// and the expiry of superseded fallback keys once the to-device backlog is drained (EI 1.13, 1.14). The
    /// own user's list is followed first, whatever rooms the account shares: the user's other devices must be
    /// known to answer their verification, key and secret requests (EI 1.22, 1.24; PN-S49) even when no
    /// encrypted room ever tracks the user, so every batch makes sure the own user is tracked (a no-op once it
    /// is) and `device_lists.left` never untracks it. The fallback report goes first among the key updates: one
    /// upload exists at a time, and a rotating upload also tops up the one-time keys, while a replenishing one
    /// would leave a used fallback key in place. A person the changed list names along with one of their membership
    /// events, within a minute of their last answer, is marked dirty but read only once the minute is up
    /// (`DeviceTracker.markChanged`, `readHeldBack`): a server may name them in every sync that carries such an event. Last, the refused devices that qualify now are caught up, at most
    /// `ShareCatchUp.sessionsPerPass` sessions per batch.
    package func applyKeyMetadata(_ metadata: KeyMetadata, context: IngestContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try tracker.track([device.user], in: &txn)
        switch context.continuity {
        case .incremental:
            if metadata.deviceListsUnreadable {
                // The section that named whose devices changed could not be read: any tracked list may be stale, and
                // nothing else would say so before that user's next change (audit once-and-order-2, G1-3).
                try tracker.markAllDirty(in: &txn)
            }
            if case .known(let lists) = metadata.deviceLists {
                // A user named for one of their membership events within a minute of their last answer is read once the
                // minute is up (`markChanged`); any other is read at once.
                _ = try tracker.markChanged(
                    lists.changed.compactMap(\.validValue), explained: metadata.membershipEventUsers,
                    now: UploadKeysKind.stamp(context.serverTime, clock: clock), in: &txn)
                try tracker.untrack(lists.left.compactMap(\.validValue).filter { $0 != device.user }, in: &txn)
            }
        case .initial(previous: .none):
            try tracker.markAllDirty(in: &txn)
            // The store's first batch: this device starts receiving now, by the server's clock. Its `Date` header
            // names the whole second, so the batch is taken to start at that second's end: an event sent earlier in it
            // predates the device. A store that synced before keeps no instant it never recorded, so its older
            // messages are never said to predate it.
            if case .known(let date) = context.serverTime {
                try IdentityBindingStore.recordDeviceSince(ServerInstant(milliseconds: date.milliseconds + 999), in: &txn)
            }
        case .initial(previous: .some(let previous)):
            try tracker.changes(since: previous, until: context.nextBatch, in: &txn)
        }
        try tracker.readHeldBack(now: UploadKeysKind.stamp(context.serverTime, clock: clock), in: &txn)
        try keys.applyFallbackReport(metadata.unusedFallbackKeyTypes, issuedAt: context.issuedAtCommit, in: &txn)
        try keys.applyCounts(metadata.oneTimeKeyCounts, issuedAt: context.issuedAtCommit, in: &txn)
        if context.toDeviceCount < Self.drainedBatchLimit, case .known(let now) = UploadKeysKind.stamp(context.serverTime, clock: clock) {
            try PreKeyRetention.expireFallbacks(now: now, in: &txn)
        }
        try catchUp.pass(creator: creator, in: &txn)
    }

    /// Step 5, per room (and per state part of an oversized room): members who join or are invited to a room
    /// that is encrypted or not known to be unencrypted are tracked; a departure, or in a limited timeline any
    /// membership other than a join, retires the room's outbound session (S5).
    package func applyMembershipChanges(_ changes: MembershipChanges, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch changes.encryption {
        case .encrypted, .unknown:
            let arriving = changes.transitions.filter { $0.after.receivesKeys }.map(\.user)
            if !arriving.isEmpty {
                try tracker.track(arriving, in: &txn)
            }
        case .unencrypted:
            break
        }
        let departed = changes.transitions.contains { $0.before.receivesKeys && !$0.after.receivesKeys }
        let limitedNonJoin =
            changes.timeline == .limited && changes.transitions.contains { $0.after != .present(.join) }
        guard departed || limitedNonJoin, case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
    }

    /// DC's continuity-loss transaction (DC 6.8): every tracked list becomes dirty at once, so no share is
    /// prepared from a list that predates the loss.
    package func continuityLost(in txn: inout WriteTransaction) throws(StoreFailure) {
        try tracker.markAllDirty(in: &txn)
    }
}

/// The value of a valid item.
extension Decoded {
    /// The decoded value when the item is valid.
    var validValue: Value? {
        switch self {
        case .valid(let value, _): value
        case .unrecognized, .malformed: nil
        }
    }
}
