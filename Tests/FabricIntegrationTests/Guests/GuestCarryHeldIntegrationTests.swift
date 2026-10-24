import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import OSLog
import Testing

/// `sync.carryHeld` against a retired guest store whose previous owner can still commit (DC 9.10; PLAN W12.4 build note
/// d), through the production `ProcessRuntime` and its `RuntimeHeldSources`.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestCarryHeldIntegrationTests {
    /// The guest reads a room up to the older of two messages, then up to the newer one; its upgrade is interrupted
    /// (`upgrade_emulation(old_token: .revokedAtAnswer)` with the `/register` answer dropped) and its runtime stops. The
    /// test then holds the guest store's `owner.lock` in-process with a fenced writer, as a guest owner that is still
    /// yielding holds it, and commits the older held position back into the outbox. A password sign-in as the guest's user
    /// replaces the guest, and a new production runtime owns the member's store: its `sync.carryHeld` finds the guest
    /// store's owner able to commit and waits (its notice is logged, and nothing is carried yet). The previous owner then
    /// commits the newer position and releases the lock; the carry applies it, and tuwunel receives exactly one receipt
    /// for the room, at the newer message. A carry that does not wait for the lock (its owner check answering "free")
    /// carries the older position at once, so the wait is never logged and the newer position never published.
    @Test func aPositionTheYieldingGuestOwnerCommitsAfterTheCarryBeganIsPublishedOnce() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let run = try await GuestRun.start(scenario)
            let room = try await GuestRooms.joinOne(run, member: member)
            let older = try await GuestRooms.send("older", in: room, as: member, scenario: scenario)
            let newer = try await GuestRooms.send("newer", in: room, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([older, newer], of: run)
            try await GuestPositions.markRead(older, in: room, run: run)
            let olderPosition = try await HeldPositions.waitForRow(at: older, of: run)
            try await GuestPositions.markRead(newer, in: room, run: run)
            let newerPosition = try await HeldPositions.waitForRow(at: newer, of: run)
            try await scenario.proxy.emulateGuestUpgrade(
                .inPlace, oldToken: .revokedAtAnswer, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let responder = DroppingAnswerResponder(proxy: scenario.proxy, token: scenario.instance.registrationToken)
            _ = await run.upgrade.attempt(run.account, password: Passphrase("chosen-pw"), responder: responder)
            _ = try await eventuallyFinds("the guest is soft logged out by the interrupted upgrade", timeout: .seconds(90)) {
                try await run.current().stage == .softLoggedOut(.upgradeInterrupted) ? true : nil
            }
            await run.stop()
            let previousOwner = try await YieldingGuestOwner.take(run.account, in: scenario)
            try await previousOwner.commit(olderPosition, in: room)
            let mark = try await scenario.proxy.logMark()

            // Act
            let signedIn = try await scenario.signIn(user: run.row.userId.rawValue, password: "chosen-pw")
            let start = Date()
            let created = try MemberRuntime.account(of: signedIn)
            let memberRuntime = try await MemberRuntime.start(created, in: scenario)
            let memberReaders = try scenario.readers(of: created)
            let carryStart = try await CarryStart.observe(source: run.account, in: memberReaders, since: start)
            try await previousOwner.commit(newerPosition, in: room)
            await previousOwner.release()
            try await GuestPositions.waitUntilCarried(from: run.account, in: memberReaders)
            try await GuestPositions.waitUntilPublished(in: memberReaders)
            await memberRuntime.stop()
            let receipts = try await GuestPositions.receipts(since: mark, in: scenario)
                .compactMap { $0.path.removingPercentEncoding }
                .filter { $0.contains("/rooms/\(room.rawValue)/receipt/") }

            // Assert
            #expect(carryStart == .waitedForThePreviousOwner)
            #expect(receipts == ["/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(newer.rawValue)"])
        }
    }
}

/// How `sync.carryHeld` first met a source whose previous owner holds its `owner.lock`.
enum CarryStart: Sendable, Equatable {
    /// It logged that the previous owner may still commit and carried nothing.
    case waitedForThePreviousOwner
    /// It recorded the source in `carried_from` while the lock was held.
    case carriedWhileHeld

    /// Waits until the member store `readers` read carried `source`, or the process logged the carry's wait since
    /// `start`; which came first.
    static func observe(source: AccountKey, in readers: ReaderPool, since start: Date) async throws -> CarryStart {
        try await eventuallyFinds("the carry met the guest store's previous owner", timeout: .seconds(90)) {
            let carried = try await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(CarriedSourceProbe.ofKey, source.rawValue).first ?? 0
            }.value
            if carried > 0 {
                return .carriedWhileHeld
            }
            return try Self.waitLogged(since: start) ? .waitedForThePreviousOwner : nil
        }
    }

    /// Whether this process logged `sync.carryHeld`'s wait for a previous owner since `start` (read in-process, without
    /// attaching to anything).
    private static func waitLogged(since start: Date) throws -> Bool {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", BuildIdentity.bundleIdentifier, LogCategory.sync.rawValue)
        return try store.getEntries(at: store.position(date: start), matching: predicate).contains { entry in
            entry.composedMessage.hasPrefix("a retired guest store's previous owner may still commit")
        }
    }
}

/// The guest store's previous owner while it yields: the test holds the store's `owner.lock` through a fenced writer of
/// its own and commits held positions as that owner's last transactions would.
struct YieldingGuestOwner {
    /// The writer, proof that this "process" owns the store.
    let writer: FencedWriter

    /// Takes the guest store `account`'s `owner.lock` as the app, after its custody check published its key.
    static func take(_ account: AccountKey, in scenario: GuestScenario) async throws -> YieldingGuestOwner {
        let environment = scenario.environment
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        let verdict = await custody.check(account, deadline: .background)
        guard case .usable = verdict else {
            throw YieldingOwnerError.storeNotUsable("\(verdict)")
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(
            store: store, lease: lease, registry: .empty, sealing: environment.custodian.sealingKey(for: account), feed: ChangeFeed())
        return YieldingGuestOwner(writer: writer)
    }

    /// Commits `position` as the room's held read position.
    func commit(_ position: HeldPosition, in room: RoomId) async throws {
        let now = ContinuousClock.now
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try txn.execute(HeldPositionUpdate.move, Parameters(position.event, position.key, room.rawValue), effect: .bookkeeping)
        }
    }

    /// Releases the lock: the owner's yield is over.
    func release() async {
        await writer.release()
    }
}

/// Why the test could not stand in for the guest store's previous owner.
enum YieldingOwnerError: Error {
    /// The store's custody check did not pass; its verdict.
    case storeNotUsable(String)
}

/// The member's runtime after the sign-in.
struct MemberRuntime {
    /// The runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>

    /// The account a sign-in created.
    static func account(of state: SignInState) throws -> AccountKey {
        guard case .signedIn(let created) = state else {
            throw GuestRunError.notSignedIn("not signed in: \(state)")
        }
        return created
    }

    /// A production runtime over the scenario's environment that owns `account`.
    static func start(_ account: AccountKey, in scenario: GuestScenario) async throws -> MemberRuntime {
        let runtime = try scenario.processRuntime()
        let running = Task { await runtime.run() }
        _ = try await scenario.owner(of: account, in: runtime)
        return MemberRuntime(runtime: runtime, running: running)
    }

    /// Stops the runtime.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
    }
}

/// A held read position of the guest store, as its outbox row holds it.
struct HeldPosition: Sendable, SQLRowDecodable {
    /// The event's integer.
    let event: Int64
    /// The event's order key.
    let key: [UInt8]

    /// Decodes `event_nid, desired_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.int64(0)
        key = try row.blob(1)
    }
}

/// The guest store's held read positions.
enum HeldPositions {
    /// Waits until the guest's outbox holds its read receipt at `event`; the row.
    static func waitForRow(at event: EventId, of run: GuestRun) async throws -> HeldPosition {
        let readers = try run.scenario.readers(of: run.account)
        return try await eventuallyFinds("the guest's outbox holds the position", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(HeldPositionProbe.atEvent, event.rawValue) }.value.first
        }
    }
}

/// The guest outbox's public read receipt at an event.
private enum HeldPositionProbe: StoreQuery {
    /// By event ID.
    case atEvent

    /// The event ID.
    typealias Bindings = String
    /// The row.
    typealias Row = HeldPosition

    /// The SQL: kind 1 is a public read receipt.
    var sql: StaticString {
        """
        SELECT o.event_nid, o.desired_key FROM receipt_outbox AS o JOIN event_ref AS e ON e.event_nid = o.event_nid
        WHERE e.event_id = ?1 AND o.kind = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Sets a room's held read position.
private enum HeldPositionUpdate: StoreStatement {
    /// To an event at its key.
    case move

    /// The event's integer, its key and the room ID.
    typealias Bindings = Parameters<Int64, [UInt8], String>

    /// The SQL: kind 1 is a public read receipt.
    var sql: StaticString {
        """
        UPDATE receipt_outbox SET event_nid = ?1, desired_key = ?2
        WHERE kind = 1 AND room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?3)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether the member store carried a source.
private enum CarriedSourceProbe: StoreQuery {
    /// By the source's account key.
    case ofKey

    /// The account key.
    typealias Bindings = String
    /// The number of rows.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM carried_from WHERE account_key = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
