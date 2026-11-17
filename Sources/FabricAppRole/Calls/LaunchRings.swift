internal import FabricCore
internal import FabricNotify
package import FabricStore
package import FabricSync
package import FabricVoIP
internal import os

/// Rings in the app the calls that already ring when it launches (spec `voip_events.md` "Call Event Liveness", lines
/// 68-69: an invite found still valid on startup is signalled, but only once a sync from the homeserver completed).
///
/// The intake reads only the events stored after it started (`CallIntake.start(of:)`), so an invite the agent stored and
/// rang for while the app was quit never reached the app's registry: the system's ring sounded, and the app showed no
/// ring mirror and no Join. The system ring is the notification ledger's (`notify_ring`, PN 1.9), which the store's
/// owner keeps for both roles: it ends a ring when its call is answered, declined or hung up anywhere, when the user
/// leaves, and at its deadline on the homeserver's clock. So this part asks the ledger, not the clock:
///
/// 1. it waits until the stored sync position is that of a response received after the app started (its machine
///    receipt, the same boot session and no earlier than `started`, whichever process applied it), so a hangup or an
///    answer elsewhere still in flight at launch is in the store first. The start is a stamp taken when the calls are
///    built, never a position read when this task first runs: on a busy Mac the first response after the start can be
///    applied before then, and a baseline read then waited for a second one, leaving a call that rings at launch out
///    of the app until the next sync (up to a long poll later; 2026-11-17). Nothing is read for it before the first
///    frame. A position without a receipt (a continuity loss) counts once it changes from the first one this task reads;
///
/// 2. it reads the ledger's open rings whose invite was stored before the intake started (later invites are the
///    intake's), and hands each still-presentable invite to the registry, which shows its ring mirror (silent: the
///    system's notification already rang, so the call rings once), starting the TURN credentials' fetch first as the
///    intake does for a ring, so an answer rarely waits for it;
/// 3. it follows those rings until the ledger ends each, and ends the in-app presentation of one the ledger ended at its
///    deadline (`CallSessionRegistry.stopRinging(_:)`), since the registry, which cannot know how long the invite
///    waited in the store, times it from launch. Answers, declines and hangups reach the registry as call events through
///    the intake, as for any ring.
///
/// An invite the ledger never rang for (a public room, silent push rules, a catch-up arrival, an account not offered
/// calls) or already ended (answered on another device, expired) is never presented.
///
/// ```swift
/// let started = environment.machine.stamp(environment.time.continuousNow)
/// let rings = LaunchRings(readers: readers, feed: feed, registry: registry, intake: intake, start: start, started: started)
/// group.addTask { await rings.run() }
/// ```
nonisolated package struct LaunchRings: Sendable {
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed, which carries the commits of whichever process owns the store.
    private let feed: ChangeFeed
    /// The account's call sessions.
    private let registry: CallSessionRegistry
    /// The intake: the stored invites and the admission of an invite.
    private let intake: CallIntake
    /// Where the intake starts: rings of invites after it are the intake's.
    private let start: CallIntakeStart
    /// The machine's stamp of the app's start: a sync response received after it is a sync after launch.
    private let started: ReceiptStamp

    /// The launch rings of `registry` over `readers` and `feed`, for the invites stored before `start`, once a sync
    /// response received after `started` (the app's start) is applied.
    package init(
        readers: ReaderPool, feed: ChangeFeed, registry: CallSessionRegistry, intake: CallIntake, start: CallIntakeStart, started: ReceiptStamp
    ) {
        self.readers = readers
        self.feed = feed
        self.registry = registry
        self.intake = intake
        self.start = start
        self.started = started
    }

    /// Waits for the first sync after launch, presents the rings still open then, and follows them until the ledger ended
    /// each or the calling task is cancelled.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var firstSeen: LaunchSyncMark??
        while true {
            let now = await position()
            let first = firstSeen ?? now
            firstSeen = first
            if Self.syncedSinceStart(now, started: started, firstSeen: first) {
                break
            }
            _ = subscription.drain()
            guard !Task.isCancelled, await wakeups.next() != nil else {
                return
            }
        }
        var followed: [CallKey] = []
        for ring in await openRings() where start.precedes(ring.invite) {
            guard case .signal(let invite, let age, let joinRule) = await intake.invite(of: ring.call),
                await intake.admits(inviteIn: ring.call.room) == .answerable
            else {
                continue
            }
            await intake.ringArrived()
            await registry.receive(invite, in: ring.call.room, age: age, sinceReceipt: .zero, joinRule: joinRule)
            followed.append(ring.call)
            Log.voip.info("an invite still ringing at launch is presented in the app")
        }
        while !followed.isEmpty {
            let open = Set(await openRings().map(\.call))
            for call in followed where !open.contains(call) {
                await registry.stopRinging(call)
            }
            followed.removeAll { !open.contains($0) }
            _ = subscription.drain()
            guard !followed.isEmpty, !Task.isCancelled, await wakeups.next() != nil else {
                return
            }
        }
    }

    /// Whether `position` is that of a sync response received after `started`: its machine receipt is of the same boot
    /// session and not earlier. Without a receipt on either side (the machine clock unavailable, a position written
    /// without one), whether it changed from `firstSeen`, the first this task read.
    static func syncedSinceStart(_ position: LaunchSyncMark?, started: ReceiptStamp, firstSeen: LaunchSyncMark?) -> Bool {
        guard let position else {
            return false
        }
        switch (started, position.receipt) {
        case (.machine(let start), .machine(let receipt)):
            return receipt.bootSession == start.bootSession && receipt.nanoseconds >= start.nanoseconds
        case (.machine, .unstamped), (.unstamped, .machine), (.unstamped, .unstamped):
            return position != firstSeen
        }
    }

    /// The stored sync position with the receipt of the response that wrote it; it changes with every response applied.
    private func position() async -> LaunchSyncMark? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> LaunchSyncMark? in
                try snapshot.query(SyncReceiptQuery.current, NoBindings()).first
            }.value
        } catch {
            Log.voip.error("the sync position could not be read for the launch rings: \(cases: error)")
            return nil
        }
    }

    /// The notification ledger's open rings.
    private func openRings() async -> [OpenRing] {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [OpenRing] in
                try LedgerRings.open(in: snapshot)
            }.value
        } catch {
            Log.voip.error("the open rings could not be read: \(cases: error)")
            return []
        }
    }
}

/// The stored sync position and the machine receipt of the response that wrote it.
nonisolated struct LaunchSyncMark: Sendable, Equatable, SQLRowDecodable {
    /// The `next_batch` the stream continues from, while streaming.
    let token: String?
    /// The continuity epoch.
    let epoch: Int64
    /// The machine receipt of that response, when it was recorded.
    let receipt: ReceiptStamp

    /// Decodes the columns of `SyncReceiptQuery`; a boot session without its clock reading, or the reverse, reads as no
    /// receipt.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        token = try row.optionalText(0)
        epoch = try row.int64(1)
        switch (try row.optionalBlob(2), try row.optionalInt64(3)) {
        case (.some(let boot), .some(let nanoseconds)): receipt = .machine(MachineReceipt(bootSession: boot, nanoseconds: nanoseconds))
        case (.none, _), (_, .none): receipt = .unstamped
        }
    }
}

/// The stored sync position.
nonisolated private enum SyncReceiptQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The position.
    typealias Row = LaunchSyncMark

    /// The SQL.
    var sql: StaticString { "SELECT token, continuity_epoch, received_boot, received_ns FROM sync_position WHERE id = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
