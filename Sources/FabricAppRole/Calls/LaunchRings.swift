internal import FabricCore
internal import FabricNotify
package import FabricStore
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
/// 1. it waits for the first sync response committed after the app started (`sync_position` moved, whichever process
///    applied it), so a hangup or an answer elsewhere still in flight at launch is in the store first;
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
/// let rings = LaunchRings(readers: readers, feed: feed, registry: registry, intake: intake, start: start)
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

    /// The launch rings of `registry` over `readers` and `feed`, for the invites stored before `start`.
    package init(readers: ReaderPool, feed: ChangeFeed, registry: CallSessionRegistry, intake: CallIntake, start: CallIntakeStart) {
        self.readers = readers
        self.feed = feed
        self.registry = registry
        self.intake = intake
        self.start = start
    }

    /// Waits for the first sync after launch, presents the rings still open then, and follows them until the ledger ended
    /// each or the calling task is cancelled.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        let launched = await position()
        while await position() == launched {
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

    /// The stored sync position with the receipt of the response that wrote it; it changes with every response applied.
    private func position() async -> SyncReceipt? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> SyncReceipt? in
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
nonisolated private struct SyncReceipt: Sendable, Equatable, SQLRowDecodable {
    /// The `next_batch` the stream continues from, while streaming.
    let token: String?
    /// The continuity epoch.
    let epoch: Int64
    /// The machine's continuous clock at the receipt of that response, when it was recorded.
    let receivedNanoseconds: Int64?

    /// Decodes the columns of `SyncReceiptQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        token = try row.optionalText(0)
        epoch = try row.int64(1)
        receivedNanoseconds = try row.optionalInt64(2)
    }
}

/// The stored sync position.
nonisolated private enum SyncReceiptQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The position.
    typealias Row = SyncReceipt

    /// The SQL.
    var sql: StaticString { "SELECT token, continuity_epoch, received_ns FROM sync_position WHERE id = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
