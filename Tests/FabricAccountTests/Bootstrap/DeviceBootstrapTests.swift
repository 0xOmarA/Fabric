import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// The device bootstrap checklist (EI 1.12): what an evaluation does with each item's stored state, its
/// driver's condition and the intent it recorded.
@Suite(.scratchDirectory)
struct DeviceBootstrapTests {
    /// A fresh checklist starts the driven item's work and records its intent; a second evaluation keeps the same
    /// live intent instead of starting another; once the condition holds the item is done and stays done; items
    /// without a driver stay pending as reported elsewhere.
    @Test func evaluationStartsOnceKeepsLiveWorkAndMarksDone() async throws {
        // Arrange
        let fixture = try await BootstrapFixture.make()
        let driver = fixture.driver(.retiredSessionsOffered)

        // Act
        let first = try await fixture.evaluate([driver])
        let second = try await fixture.evaluate([driver])
        driver.meet()
        let third = try await fixture.evaluate([driver])
        driver.unmeet()
        let fourth = try await fixture.evaluate([driver])

        // Assert
        guard case .inProgress(let started) = first[.retiredSessionsOffered] else {
            Issue.record("no work was started: \(first[.retiredSessionsOffered])")
            return
        }
        #expect(second[.retiredSessionsOffered] == .inProgress(started))
        #expect(driver.starts == 1)
        #expect(third[.retiredSessionsOffered] == .done)
        #expect(fourth[.retiredSessionsOffered] == .done)
        #expect(first[.agentRegistered] == .reportedElsewhere)
        #expect(Set(first.standing.keys) == Set(BootstrapItem.allCases))
    }

    /// An item whose recorded intent failed (or was cancelled) is started again, with the new intent recorded.
    @Test func failedWorkIsStartedAgain() async throws {
        // Arrange
        let fixture = try await BootstrapFixture.make()
        let driver = fixture.driver(.retiredSessionsOffered)
        guard case .inProgress(let first) = try await fixture.evaluate([driver])[.retiredSessionsOffered] else {
            Issue.record("no work was started")
            return
        }
        try await fixture.fail(first)

        // Act
        let again = try await fixture.evaluate([driver])

        // Assert
        guard case .inProgress(let second) = again[.retiredSessionsOffered] else {
            Issue.record("the failed work was not started again: \(again[.retiredSessionsOffered])")
            return
        }
        #expect(second != first)
        #expect(driver.starts == 2)
    }

    /// A declined item is never evaluated again, and an item waiting for the user records no intent.
    @Test func declinedItemsStayDeclinedAndPromptsRecordNoIntent() async throws {
        // Arrange
        let fixture = try await BootstrapFixture.make()
        let declined = fixture.driver(.backupDecided)
        let prompt = RetiredSessionsDriver(offering: [try DeviceId("OLDDEVICE")])
        _ = try await fixture.evaluate([declined, prompt])
        try await fixture.store { txn throws(StoreFailure) in try DeviceBootstrap.record(.backupDecided, as: .declined, in: &txn) }

        // Act
        let checklist = try await fixture.evaluate([declined, prompt])
        let rows = try await fixture.rows()

        // Assert
        #expect(checklist[.backupDecided] == .declined)
        #expect(checklist[.retiredSessionsOffered] == .awaitingUser)
        #expect(declined.starts == 1)
        #expect(rows.first { $0.item == .retiredSessionsOffered }?.work == BootstrapWork.none)
        #expect(rows.first { $0.item == .backupDecided }?.state == .declined)
    }

    /// With no retired device to offer, the retired-sessions item is done at once.
    @Test func noRetiredDeviceToOfferIsDoneAtOnce() async throws {
        // Arrange
        let fixture = try await BootstrapFixture.make()

        // Act
        let checklist = try await fixture.evaluate([RetiredSessionsDriver(offering: [])])

        // Assert
        #expect(checklist[.retiredSessionsOffered] == .done)
    }
}

/// A store with the work and account modules, and the intent kinds a driver can start.
struct BootstrapFixture {
    /// The store's writer.
    let writer: FencedWriter
    /// The registered kinds.
    let kinds: IntentKindRegistry

    /// A fresh store, acquired.
    static func make() async throws -> BootstrapFixture {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, AccountModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: FixedKey(), feed: ChangeFeed())
        var kinds = IntentKindRegistry()
        try kinds.register(
            AccountOperationKind<RenameDeviceOperation>(
                context: OperationContext(
                    sender: ScriptedSender(), account: account, user: try UserId("@alice:example.org"),
                    homeserver: try HomeserverURL(validating: "https://example.org"), facts: FixedServerFacts.legacyServer)))
        return BootstrapFixture(writer: writer, kinds: kinds)
    }

    /// A driver of `item` whose condition the test switches, starting a rename intent.
    func driver(_ item: BootstrapItem) -> SwitchedDriver {
        SwitchedDriver(item: item, creator: IntentCreator(kinds: kinds))
    }

    /// One evaluation with `drivers`.
    func evaluate(_ drivers: [any BootstrapItemDriver]) async throws -> BootstrapChecklist {
        try await store { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers(drivers), in: &txn) }
    }

    /// The stored rows.
    func rows() async throws -> [BootstrapRow] {
        try await store { txn throws(StoreFailure) in
            try txn.query(BootstrapRowsProbe.all, NoBindings())
        }
    }

    /// Marks `intent` failed, as the engine does after a definitive rejection.
    func fail(_ intent: IntentID) async throws {
        try await store { txn throws(StoreFailure) in try txn.execute(FailIntent.byID, intent.bytes, effect: .bookkeeping) }
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func store<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context, body).value
    }
}

/// A driver whose condition the test switches and which counts its starts.
final class SwitchedDriver: BootstrapItemDriver {
    /// The item.
    let item: BootstrapItem
    /// Creates the intents it starts.
    private let creator: IntentCreator
    /// The condition and the starts.
    private let state = Mutex(SwitchState())

    /// A driver of `item`.
    init(item: BootstrapItem, creator: IntentCreator) {
        self.item = item
        self.creator = creator
    }

    /// The condition holds from now on.
    func meet() {
        state.withLock { $0.condition = .met }
    }

    /// The condition no longer holds.
    func unmeet() {
        state.withLock { $0.condition = .unmet }
    }

    /// How many times work was started.
    var starts: Int {
        state.withLock { $0.starts }
    }

    /// The switched condition.
    func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        state.withLock { $0.condition }
    }

    /// Starts a new rename intent.
    func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        state.withLock { $0.starts += 1 }
        let id = IntentID.random()
        _ = try creator.insert(
            NewIntent<AccountOperationKind<RenameDeviceOperation>>(
                id: id, payload: AccountOperationPayload(RenameDeviceOperation(device: try Self.device(), name: "x")),
                key: IdempotencyKey(kind: RenameDeviceOperation.kindID, naturalText: id.description), source: .internalWork,
                dependencies: [], trace: TraceID.random()),
            in: &txn)
        return .intent(id)
    }

    /// A device ID.
    private static func device() throws(StoreFailure) -> DeviceId {
        guard let device = try? DeviceId("ALICEDEVICE") else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "device"))
        }
        return device
    }
}

/// The switched state.
private struct SwitchState {
    /// The condition.
    var condition = BootstrapCondition.unmet
    /// The starts.
    var starts = 0
}

/// A fixed sealing key.
struct FixedKey: SealingKeyProvider {
    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        guard let key = try? SealingKey(SecretBytes(Array(repeating: 9, count: 32))) else {
            return .unavailable(.interactionRequired)
        }
        return .available(key)
    }
}

/// Every stored checklist row.
enum BootstrapRowsProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = BootstrapRow

    /// The SQL.
    var sql: StaticString { "SELECT item, state, intent_id FROM device_bootstrap ORDER BY item" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Marks an intent failed.
enum FailIntent: StoreStatement {
    /// By its ID.
    case byID

    /// The ID bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { #"UPDATE intent SET state = 5, terminal_reason = '["gaveUp"]' WHERE intent_id = ?"# }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
