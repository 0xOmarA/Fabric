internal import FabricJSON
package import FabricCore
internal import FabricProtocol
package import FabricStore
internal import os

/// The receive side of history sharing (EI 1.30, spec "Receiving a key bundle event"): an `m.room_key_bundle`
/// is kept until this account joins its room from an invite sent by the bundle's sender, and imported only when
/// the join and the bundle are at most 24 hours apart by the homeserver's clock, in either order. A bundle
/// with no qualifying join waits for a later invite-and-join from the same user, so an attacker cannot make the
/// client download large useless files (the spec's DoS rule).
///
/// DC reports this account's joins (`joined`, from the transaction that applies the join). Each report also opens
/// the pair's 24-hour window (`BundleJoinWindows`), which EI keeps itself because DC forgets the inviter once the
/// join replaces the invite, so a bundle that arrives after its join finds it (`RoomKeyBundleConsumer`).
///
/// ```swift
/// try HistoryBundles.joined(room, invitedBy: alice, at: joinedAt, in: &txn)   // DC: invite → join
/// ```
package enum HistoryBundles {
    /// How far apart a join and a bundle may be (the spec's recommended 24 hours).
    package static let window = Duration.seconds(24 * 60 * 60)

    /// This account joined `room` at `at` from an invite sent by `inviter`: the join is recorded for a bundle that
    /// arrives later, and a bundle `inviter` already sent within the window becomes importable. Returns whether one
    /// did.
    @discardableResult
    package static func joined(_ room: RoomId, invitedBy inviter: UserId, at: ServerInstant, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        try BundleJoinWindows.record(room, inviter: inviter, at: at, in: &txn)
        guard case .interned(let roomNid) = try txn.lookup(room), case .interned(let inviterNid) = try txn.lookup(inviter),
            let bundle = try PendingBundleStore.bundle(room: roomNid, inviter: inviterNid, in: txn), bundle.state == .stored,
            qualifies(join: at, bundle: bundle.receivedAt)
        else {
            return false
        }
        try PendingBundleStore.setState(.importing, room: roomNid, inviter: inviterNid, in: &txn)
        Log.crypto.info("history bundle accepted for import after the join")
        return true
    }

    /// Whether a join at `join` and a bundle received at `bundle` are close enough.
    static func qualifies(join: ServerInstant, bundle: ServerInstant) -> Bool {
        let apart = join > bundle ? bundle.duration(to: join) : join.duration(to: bundle)
        return apart <= window
    }
}

/// `m.room_key_bundle` arriving over Olm (EI 1.16 routing table, 1.30): stores the bundle per room and sender,
/// and marks it importable at once when this account joined the room from the sender's invite within the window
/// (the join DC reported earlier, recorded in `BundleJoinWindows`).
///
/// Only an Olm-encrypted bundle reaches here (a plaintext one is refused by the ingest). Its arrival time is the
/// homeserver's clock (EI E9); before any response has given that clock, the bundle cannot be placed in time and
/// is dropped with a log, as is a content that does not decode.
///
/// ```swift
/// let ingest = CryptoIngest(device: own, creator: creator, sources: sources, consumers: [RoomKeyBundleConsumer(clock: clock)])
/// ```
package struct RoomKeyBundleConsumer: ToDeviceConsumer {
    /// The homeserver's clock.
    private let clock: any HomeserverClock

    /// A consumer stamping bundles with `clock`.
    package init(clock: any HomeserverClock) {
        self.clock = clock
    }

    /// `m.room_key_bundle`.
    package var eventTypes: Set<String> { ["m.room_key_bundle"] }

    /// Stores one bundle.
    package func consume(_ event: IngestedToDevice, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .olm = event.channel, let content = try? RoomKeyBundleContent(json: try JSONDocument.parse(event.content.encoded()).root) else {
            Log.crypto.notice("m.room_key_bundle not over Olm or malformed; ignored")
            return
        }
        guard case .known(let now) = clock.now() else {
            Log.crypto.notice("m.room_key_bundle before the homeserver's clock is known; ignored")
            return
        }
        let room = try txn.intern(content.roomId)
        let inviter = try txn.intern(event.sender)
        try PendingBundleStore.store(room: room, inviter: inviter, file: content.file.jsonValue().encoded(), receivedAt: now, in: &txn)
        if case .joined(let joinedAt) = try BundleJoinWindows.join(content.roomId, inviter: event.sender, in: txn),
            HistoryBundles.qualifies(join: joinedAt, bundle: now)
        {
            try PendingBundleStore.setState(.importing, room: room, inviter: inviter, in: &txn)
        }
        Log.crypto.info("history bundle stored")
    }
}
