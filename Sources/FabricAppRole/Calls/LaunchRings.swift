internal import FabricCore
package import FabricNotify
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
/// A read that fails drops nothing: an invite or a ledger that could not be read is read again at the next commit, for
/// as long as the ledger keeps the ring open, so a call still ringing shows its ring mirror and Join once the store reads
/// again, rather than only the system's notification for the whole call.
///
/// ```swift
/// let started = environment.machine.stamp(environment.time.continuousNow)
/// let rings = LaunchRings(readers: readers, feed: feed, registry: registry, intake: intake, start: start, started: started)
/// group.addTask { await rings.run() }
/// ```
nonisolated package struct LaunchRings: Sendable {
    /// What it reads and does: the account's store and call registry in the app.
    private let side: any LaunchRingSide
    /// The account's UI feed, which carries the commits of whichever process owns the store.
    private let feed: ChangeFeed
    /// Where the intake starts: rings of invites after it are the intake's.
    private let start: CallIntakeStart
    /// The machine's stamp of the app's start: a sync response received after it is a sync after launch.
    private let started: ReceiptStamp

    /// The launch rings of `registry` over `readers` and `feed`, for the invites stored before `start`, once a sync
    /// response received after `started` (the app's start) is applied.
    package init(
        readers: ReaderPool, feed: ChangeFeed, registry: CallSessionRegistry, intake: CallIntake, start: CallIntakeStart, started: ReceiptStamp
    ) {
        self.init(side: StoredLaunchRingSide(readers: readers, registry: registry, intake: intake), feed: feed, start: start, started: started)
    }

    /// The launch rings that `side` reads and presents, woken by the commits of `feed`, for the invites stored before
    /// `start`, once a sync response received after `started` is applied; tests stand in for the store and the registry
    /// here.
    package init(side: any LaunchRingSide, feed: ChangeFeed, start: CallIntakeStart, started: ReceiptStamp) {
        self.side = side
        self.feed = feed
        self.start = start
        self.started = started
    }

    /// Waits for the first sync after launch, presents the rings still open then, and follows them until the ledger ended
    /// each or the calling task is cancelled. A ring whose invite could not be read is read again at each commit while
    /// the ledger keeps it open, and presented once it is read; a ledger that could not be read ends no ring and is
    /// read again at the next commit, so a failed read neither drops a ring still ringing nor ends one in the app.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var firstSeen: LaunchSyncMark??
        while true {
            let now = await side.position()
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
        // The launch's rings whose invite is not read yet; nil until the ledger was read once after that sync.
        var unread: Set<CallKey>?
        var followed: [CallKey] = []
        while !Task.isCancelled {
            if let rings = await side.openRings() {
                let open = Set(rings.map(\.call))
                for call in followed where !open.contains(call) {
                    await side.stopRinging(call)
                }
                followed.removeAll { !open.contains($0) }
                let waiting = unread
                unread = []
                for ring in rings where waiting?.contains(ring.call) ?? start.precedes(ring.invite) {
                    switch await side.present(ring.call) {
                    case .presented: followed.append(ring.call)
                    case .unreadable: unread?.insert(ring.call)
                    case .notPresented: break
                    }
                }
            }
            guard !followed.isEmpty || unread != [] else {
                return
            }
            _ = subscription.drain()
            guard await wakeups.next() != nil else {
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
}

/// What the launch rings read and do (`LaunchRings`): in the app the account's store and call registry
/// (`StoredLaunchRingSide`); tests stand in for them.
nonisolated package protocol LaunchRingSide: Sendable {
    /// The stored sync position with the receipt of the response that wrote it, which changes with every response
    /// applied; nil when none is stored or it could not be read.
    func position() async -> LaunchSyncMark?
    /// The notification ledger's open rings; nil when they could not be read.
    func openRings() async -> [OpenRing]?
    /// Presents `call` in the app when its stored invite is still presentable.
    func present(_ call: CallKey) async -> LaunchRingPresentation
    /// Ends the in-app presentation of `call`, whose ring the ledger ended.
    func stopRinging(_ call: CallKey) async
}

/// What presenting a ring still open at launch did.
nonisolated package enum LaunchRingPresentation: Sendable, Equatable {
    /// The registry shows it.
    case presented
    /// Its invite could not be read (the store failed): it is read again at the next commit.
    case unreadable
    /// Its invite is settled or not one to present, or the account is not offered it: it is never presented.
    case notPresented
}

/// The launch rings' reads of the account's store and their presentations in its registry.
nonisolated private struct StoredLaunchRingSide: LaunchRingSide {
    /// The account's reader pool.
    let readers: ReaderPool
    /// The account's call sessions.
    let registry: CallSessionRegistry
    /// The intake: the stored invites and the admission of an invite.
    let intake: CallIntake

    /// The stored sync position with the receipt of the response that wrote it.
    func position() async -> LaunchSyncMark? {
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
    func openRings() async -> [OpenRing]? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [OpenRing] in
                try LedgerRings.open(in: snapshot)
            }.value
        } catch {
            Log.voip.error("the open rings could not be read: \(cases: error)")
            return nil
        }
    }

    /// Hands the stored invite of `call` to the registry, which shows its ring mirror (silent: the system's notification
    /// already rang), starting the TURN credentials' fetch first, when it is still presentable and admitted.
    func present(_ call: CallKey) async -> LaunchRingPresentation {
        switch await intake.invite(of: call) {
        case .unreadable:
            Log.voip.notice("an invite still ringing at launch could not be read: it is read again at the next commit")
            return .unreadable
        case .none:
            return .notPresented
        case .signal(let invite, let age, let joinRule):
            guard await intake.admits(inviteIn: call.room) == .answerable else {
                return .notPresented
            }
            await intake.ringArrived()
            await registry.receive(invite, in: call.room, age: age, sinceReceipt: .zero, joinRule: joinRule)
            Log.voip.info("an invite still ringing at launch is presented in the app")
            return .presented
        }
    }

    /// Ends the in-app presentation of `call`.
    func stopRinging(_ call: CallKey) async {
        await registry.stopRinging(call)
    }
}

/// The stored sync position and the machine receipt of the response that wrote it.
nonisolated package struct LaunchSyncMark: Sendable, Equatable, SQLRowDecodable {
    /// The `next_batch` the stream continues from, while streaming.
    package let token: String?
    /// The continuity epoch.
    package let epoch: Int64
    /// The machine receipt of that response, when it was recorded.
    package let receipt: ReceiptStamp

    /// A position from its parts.
    package init(token: String?, epoch: Int64, receipt: ReceiptStamp) {
        self.token = token
        self.epoch = epoch
        self.receipt = receipt
    }

    /// Decodes the columns of `SyncReceiptQuery`; a boot session without its clock reading, or the reverse, reads as no
    /// receipt.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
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
