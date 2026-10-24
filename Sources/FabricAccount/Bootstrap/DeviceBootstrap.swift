internal import FabricCore
package import FabricStore
internal import FabricWork

/// The device bootstrap checklist of EI 1.12 (`device_bootstrap`, module `account`): everything a new device
/// must have done before it is fully set up, persisted so that setup interrupted by a kill, a 500 or a quit
/// resumes at the next launch instead of being forgotten (auth report A7).
///
/// The creation transaction seeds every item as `pending` (`seed`), and every evaluation seeds an item a store from
/// before it existed lacks (`heldVerificationsSigned`, PLAN W12.5). On every acquisition and after every login
/// the owner calls `evaluate` in one fenced transaction with the drivers its runtime registered: a pending item
/// whose condition now holds becomes `done`; one whose recorded intent is still live keeps it; any other pending
/// item gets its driver's work started (an intent, or a prompt the user answers) and the intent's ID recorded,
/// so a second evaluation never queues the same work twice. An item without a driver in this process (PN's
/// items, reported by PN) stays as it is. The user's choices (`declined`) and other subsystems' reports are
/// recorded with `record`.
///
/// ```swift
/// try DeviceBootstrap.seed(in: &txn)                                    // creation transaction
/// let checklist = try DeviceBootstrap.evaluate(with: drivers, in: &txn) // every acquisition
/// ```
package enum DeviceBootstrap {
    /// Inserts every item as `pending`, keeping items that exist.
    package static func seed(in txn: inout WriteTransaction) throws(StoreFailure) {
        for item in BootstrapItem.allCases {
            try txn.execute(BootstrapSeed.pending, item, effect: .bookkeeping)
        }
    }

    /// The checklist as stored: every item with its state and recorded intent.
    package static func rows(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [BootstrapRow] {
        try snapshot.query(BootstrapQuery.all, NoBindings())
    }

    /// The checklist as the owner's transaction sees it (its own writes included).
    package static func rows(in txn: borrowing WriteTransaction) throws(StoreFailure) -> [BootstrapRow] {
        try txn.query(BootstrapQuery.all, NoBindings())
    }

    /// Records `state` for `item` (the user declined it, PN reports its own item done, the old-sessions offer was
    /// answered, or a done item whose condition no longer holds returns to `pending`) and forgets its intent.
    package static func record(_ item: BootstrapItem, as state: BootstrapState, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BootstrapSeed.pending, item, effect: .bookkeeping)
        try txn.execute(BootstrapUpdate.state, Parameters(state.rawValue, Optional<[UInt8]>.none, item.rawValue), effect: .bookkeeping)
    }

    /// Re-evaluates every pending item with the driver registered for it and returns where each item stands.
    package static func evaluate(with drivers: BootstrapDrivers, in txn: inout WriteTransaction) throws(StoreFailure)
        -> BootstrapChecklist
    {
        try seed(in: &txn)
        let stored = try txn.query(BootstrapQuery.all, NoBindings())
        var standing: [BootstrapItem: BootstrapStanding] = [:]
        for row in stored {
            standing[row.item] = try evaluate(row, driver: drivers.driver(for: row.item), in: &txn)
        }
        return BootstrapChecklist(standing: standing)
    }

    /// Where one stored item stands after its evaluation.
    private static func evaluate(_ row: BootstrapRow, driver: (any BootstrapItemDriver)?, in txn: inout WriteTransaction)
        throws(StoreFailure) -> BootstrapStanding
    {
        switch row.state {
        case .done: return .done
        case .declined: return .declined
        case .pending: break
        }
        guard let driver else {
            return .reportedElsewhere
        }
        if case .met = try driver.condition(in: txn) {
            try txn.execute(
                BootstrapUpdate.state, Parameters(BootstrapState.done.rawValue, Optional<[UInt8]>.none, row.item.rawValue),
                effect: .bookkeeping)
            return .done
        }
        if case .running(let id) = row.work, try isLive(id, in: txn) {
            return .inProgress(id)
        }
        let started = try driver.start(in: &txn)
        let recorded: [UInt8]? =
            switch started {
            case .intent(let id): id.bytes
            case .awaitingUser: nil
            }
        try txn.execute(
            BootstrapUpdate.state, Parameters(BootstrapState.pending.rawValue, recorded, row.item.rawValue), effect: .bookkeeping)
        switch started {
        case .intent(let id): return .inProgress(id)
        case .awaitingUser: return .awaitingUser
        }
    }

    /// Whether the intent still exists and has not settled: pending, awaiting its observation, or parked for the
    /// user (a parked intent still drives its item once the user acts).
    private static func isLive(_ id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
            return false
        }
        switch header.state {
        case .pending, .awaitingObservation, .parked: return true
        case .succeeded, .failed, .cancelled: return false
        }
    }
}

/// The work one checklist item drives (EI 1.12 "Intent" column), registered by the subsystem that owns it and
/// wired by FabricRuntime: FabricE2EE's key upload, identity gate, cross-signing and backup items, FabricAccount's
/// retired-session item.
package protocol BootstrapItemDriver: Sendable {
    /// The item.
    var item: BootstrapItem { get }
    /// Whether the item's "done when" condition holds in the store now.
    func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition
    /// Starts the work that makes the condition hold, or finds the live work already doing it.
    func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart
}

/// Whether an item's condition holds.
package enum BootstrapCondition: Sendable, Equatable {
    /// It holds: the item is done.
    case met
    /// It does not hold yet.
    case unmet
}

/// The work a driver started for an item.
package enum BootstrapStart: Sendable, Equatable {
    /// This intent drives the item.
    case intent(IntentID)
    /// Nothing runs until the user acts (a prompt, a sheet).
    case awaitingUser
}

/// The drivers one account's runtime registered, at most one per item.
package struct BootstrapDrivers: Sendable {
    /// The drivers by item.
    private let drivers: [BootstrapItem: any BootstrapItemDriver]

    /// Drivers by their items; a later driver for the same item replaces an earlier one.
    package init(_ drivers: [any BootstrapItemDriver]) {
        self.drivers = Dictionary(drivers.map { ($0.item, $0) }, uniquingKeysWith: { $1 })
    }

    /// The driver of `item`, if this process registered one.
    func driver(for item: BootstrapItem) -> (any BootstrapItemDriver)? {
        drivers[item]
    }
}

/// Where every item stands after an evaluation.
package struct BootstrapChecklist: Sendable, Equatable {
    /// Each item's standing.
    package let standing: [BootstrapItem: BootstrapStanding]

    /// The standing of `item`; an item the evaluation did not see (none: `seed` inserts them all) reads as
    /// reported elsewhere.
    package subscript(_ item: BootstrapItem) -> BootstrapStanding {
        standing[item] ?? .reportedElsewhere
    }
}

/// Where one item stands.
package enum BootstrapStanding: Sendable, Equatable {
    /// Done.
    case done
    /// The user declined it.
    case declined
    /// This intent is driving it.
    case inProgress(IntentID)
    /// It waits for the user.
    case awaitingUser
    /// No driver in this process: another subsystem reports it (PN's items).
    case reportedElsewhere
}

/// One stored item.
package struct BootstrapRow: SQLRowDecodable, Sendable, Equatable {
    /// The item.
    package let item: BootstrapItem
    /// Its state.
    package let state: BootstrapState
    /// The intent recorded as driving it.
    package let work: BootstrapWork

    /// Decodes `item, state, intent_id`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        item = try row.code(BootstrapItem.self, 0)
        state = try row.code(BootstrapState.self, 1)
        switch try row.optionalBlob(2) {
        case .none:
            work = .none
        case .some(let bytes):
            guard let id = try? IntentID(bytes: bytes) else {
                throw row.failure(2, .outOfRange)
            }
            work = .running(id)
        }
    }
}

/// The intent recorded for an item.
package enum BootstrapWork: Sendable, Equatable {
    /// None is recorded.
    case none
    /// This intent was started for it.
    case running(IntentID)
}

/// Inserts a pending item unless it exists.
private enum BootstrapSeed: StoreStatement {
    /// `INSERT OR IGNORE` at `pending`.
    case pending

    /// The item.
    typealias Bindings = BootstrapItem

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO device_bootstrap (item, state, intent_id) VALUES (?, 1, NULL)" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Sets an item's state and intent.
private enum BootstrapUpdate: StoreStatement {
    /// State and intent of one item.
    case state

    /// State code, intent ID, item code.
    typealias Bindings = Parameters<Int64, [UInt8]?, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE device_bootstrap SET state = ?, intent_id = ? WHERE item = ?" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Every item.
private enum BootstrapQuery: StoreQuery {
    /// In item order.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One item.
    typealias Row = BootstrapRow

    /// The SQL.
    var sql: StaticString { "SELECT item, state, intent_id FROM device_bootstrap ORDER BY item" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
