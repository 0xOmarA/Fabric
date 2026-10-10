package import FabricCore
package import FabricStore

/// What one pass learns from `L`, the rows the OS should show (`pending` or `delivered`), compared with `D`, the
/// delivered list read before it (PN 1.8.3 steps 2 to 5): everything the plan needs, and nothing per row beyond the
/// key of each pending first present.
///
/// A pass compares every live row with every delivered notification, and during a large catch-up both are tens of
/// thousands. Holding every row's header, each with a decoded identifier string, and the sets built from them made
/// every pass allocate megabytes of small blocks and arrays of a size the allocator caches rather than returns, which
/// kept the agent's footprint far above what it used (BB 9.1, BB-A22). So `LiveScan` reads the rows a page at a time
/// and keeps only decisions: the delivered list's identifiers absent from `L` (`D − L`), delivered rows absent from
/// `D`, pending first presents already in `D`, the first `ReconcilerPlan.addLimit` adds under either answer of the
/// permission, and the keys of the pending first presents (the sightings track them, and a withheld permission
/// decides each).
package struct LiveSummary: Sendable {
    /// Identifiers of `D` with no live row: removed (`D − L`).
    package let unlisted: [NotificationIdentifier]
    /// Delivered rows `D` lacks that are not re-added: dismissed.
    package let dismissed: [NotificationIdentifier]
    /// Pending first presents `D` already lists: recorded without an add.
    package let recordedWithoutAdd: [PresentedRevision]
    /// Every pending first present, in pass order, with whether `D` lists it.
    package let firstPresents: [FirstPresent]
    /// The adds of a pass with posting allowed, in pass order, and whether rows were left for the next pass.
    package let addsIfAllowed: AddRun
    /// The adds of a pass with posting withheld (first presents wait), in pass order, and whether rows were left.
    package let addsIfWithheld: AddRun

    /// Whether a first present waits for an add the OS does not list, so the pass needs the permission (PN 1.8.1).
    package var needsPermission: PermissionNeed {
        firstPresents.contains { $0.listing == .unlisted } ? .needed : .notNeeded
    }

}

/// A pending first present (never added) as the scan saw it.
package struct FirstPresent: Sendable, Equatable {
    /// Its key, under which the sightings track it.
    package let key: PresentedKey
    /// Whether `D` lists it.
    package let listing: Listing
}

/// Whether the delivered list holds an identifier.
package enum Listing: Sendable, Equatable {
    /// `D` lists it.
    case listed
    /// `D` does not.
    case unlisted
}

/// Whether a pass reads the permission.
package enum PermissionNeed: Sendable, Equatable {
    /// A first present waits for an add.
    case needed
    /// Nothing waits for one.
    case notNeeded
}

/// The adds a pass gives the presenter under one answer of the permission, at most `ReconcilerPlan.addLimit`.
package struct AddRun: Sendable, Equatable {
    /// The adds in pass order.
    package fileprivate(set) var adds: [ScannedAdd] = []
    /// `.more` when eligible rows were left for the next pass.
    package fileprivate(set) var remainder = PlanRemainder.none

    /// Takes `add` when the run has room; otherwise notes that rows are left.
    fileprivate mutating func offer(_ add: ScannedAdd) {
        guard adds.count < ReconcilerPlan.addLimit else {
            remainder = .more
            return
        }
        adds.append(add)
    }
}

/// One add as the scan decided it: the row at its revision, how it is recorded, and what decides its voice.
package struct ScannedAdd: Sendable, Equatable {
    /// The row and revision.
    package let revision: PresentedRevision
    /// How the add is recorded.
    package let record: AddRecord
    /// What decides how it sounds.
    package let voice: ScannedVoice
}

/// What decides how an add sounds (PN 1.8.3 step 5).
package enum ScannedVoice: Sendable, Equatable {
    /// A first present: as decided while fresh, quiet once stale; the sightings decide.
    case firstPresent(PresentedKey)
    /// Already decided.
    case fixed(AddVoice)
}

/// The scan of one pass: fed the live rows in identifier order (each consumes the delivered identifiers before it)
/// and then the pending rows in pass order, it accumulates a `LiveSummary`.
///
/// ```swift
/// var scan = LiveScan(delivered: listed, list: .shared)
/// for row in identifierOrderedRows { scan.consumeLive(row) }
/// for row in passOrderedPendingRows { scan.consumePending(row) }
/// let summary = scan.finish()
/// ```
struct LiveScan {
    /// `D`, sorted.
    private let delivered: DeliveredList
    /// Whether rows another build added are re-added.
    private let list: DeliveredListMode
    /// The position in `delivered` of the next identifier no live row has reached.
    private var cursor = 0
    /// Identifiers of `D` no live row matched.
    private var unlisted: [NotificationIdentifier] = []
    /// Delivered rows `D` lacks, dismissed.
    private var dismissed: [NotificationIdentifier] = []
    /// Delivered rows `D` lacks that another build added, re-added under `codeIdentityBoundList`.
    private var relisted: [PresentedRevision] = []
    /// Pending first presents `D` lists.
    private var recorded: [PresentedRevision] = []
    /// Every pending first present.
    private var firstPresents: [FirstPresent] = []
    /// Adds with posting allowed.
    private var allowed = AddRun()
    /// Adds with posting withheld.
    private var withheld = AddRun()

    /// The revision of a present decision; every update or re-alert takes the next one (PN 1.8.2).
    private static let firstRevision: Int64 = 1

    /// A scan against `delivered`.
    init(delivered: DeliveredList, list: DeliveredListMode) {
        self.delivered = delivered
        self.list = list
    }

    /// One live row, in identifier order: every delivered identifier before it has no live row, and a delivered row
    /// `D` lacks is dismissed or, when another build added it under `codeIdentityBoundList`, re-added.
    mutating func consumeLive(_ row: LiveRowText) {
        while let next = delivered.identifier(at: cursor), DeliveredList.precedes(next, row.identifier) {
            unlisted.append(next)
            cursor += 1
        }
        let listing: Listing
        if let next = delivered.identifier(at: cursor), next == row.identifier {
            listing = .listed
            cursor += 1
        } else {
            listing = .unlisted
        }
        guard case .delivered = row.state, case .unlisted = listing, case .added(let build) = row.addition else {
            return
        }
        switch list.relists(addedBy: build) {
        case .yes: relisted.append(PresentedRevision(identifier: row.identifier, revision: row.revision))
        case .no: dismissed.append(row.identifier)
        }
    }

    /// One pending row of `lane`, in pass order (ring lane first, then by decision).
    ///
    /// A first present the OS already lists was added without a record (a crash, a cut last pass): at its first
    /// revision it is recorded without a second add; at a later one an update changed it after the unrecorded add,
    /// so the OS may show the older revision, and it is added again quietly, in place (CR-W7-12).
    ///
    /// A later revision of a row the OS was given is added in place: quietly in the message lane, where the user had
    /// the row's one alert already (an update made before the earlier add was recorded keeps the present's sound,
    /// `PresentedDecisions.update`, and must not sound again), and as decided in the ring lane, whose re-alerts carry
    /// the ring sound.
    mutating func consumePending(_ row: PendingRowText, lane: PresentLane, under prefix: String) {
        let listing: Listing = delivered.contains(row.identifier) ? .listed : .unlisted
        let revision = PresentedRevision(identifier: row.identifier, revision: row.revision)
        switch (row.addition, listing) {
        case (.never, .listed) where row.revision > Self.firstRevision:
            firstPresents.append(FirstPresent(key: PresentedKey(row.identifier, under: prefix), listing: .listed))
            let add = ScannedAdd(revision: revision, record: .pendingRow, voice: .fixed(.quiet))
            allowed.offer(add)
            withheld.offer(add)
        case (.never, .listed):
            firstPresents.append(FirstPresent(key: PresentedKey(row.identifier, under: prefix), listing: .listed))
            recorded.append(revision)
        case (.never, .unlisted):
            let key = PresentedKey(row.identifier, under: prefix)
            firstPresents.append(FirstPresent(key: key, listing: .unlisted))
            allowed.offer(ScannedAdd(revision: revision, record: .pendingRow, voice: .firstPresent(key)))
        case (.added, .listed):
            let voice: AddVoice =
                switch lane {
                case .messages: .quiet
                case .ringing: .asDecided
                }
            let add = ScannedAdd(revision: revision, record: .pendingRow, voice: .fixed(voice))
            allowed.offer(add)
            withheld.offer(add)
        case (.added(let build), .unlisted):
            switch list.relists(addedBy: build) {
            case .yes:
                let add = ScannedAdd(revision: revision, record: .pendingRow, voice: .fixed(.quiet))
                allowed.offer(add)
                withheld.offer(add)
            case .no:
                dismissed.append(row.identifier)
            }
        }
    }

    /// The summary, once every row was consumed; the delivered identifiers past the last live row have none.
    consuming func finish() -> LiveSummary {
        while let next = delivered.identifier(at: cursor) {
            unlisted.append(next)
            cursor += 1
        }
        for revision in relisted {
            let add = ScannedAdd(revision: revision, record: .deliveredRow, voice: .fixed(.quiet))
            allowed.offer(add)
            withheld.offer(add)
        }
        return LiveSummary(
            unlisted: unlisted, dismissed: dismissed, recordedWithoutAdd: recorded, firstPresents: firstPresents, addsIfAllowed: allowed,
            addsIfWithheld: withheld)
    }
}

/// The delivered list of one pass (PN 1.8.3 step 1), filtered to the account's prefix and sorted by UTF-8 bytes,
/// the order of the store's primary key (`BINARY` collation), so live rows read in identifier order meet it in step.
/// The identifiers are the presenter's own strings; nothing is copied per notification.
package struct DeliveredList: Sendable {
    /// The identifiers, sorted.
    private let identifiers: [NotificationIdentifier]

    /// The identifiers of `delivered` under `prefix`, sorted.
    package init(_ delivered: [DeliveredNotification], under prefix: String) {
        var identifiers: [NotificationIdentifier] = []
        identifiers.reserveCapacity(delivered.count)
        for notification in delivered where notification.identifier.rawValue.utf8.starts(with: prefix.utf8) {
            identifiers.append(notification.identifier)
        }
        identifiers.sort(by: Self.precedes)
        self.identifiers = identifiers
    }

    /// Nothing delivered.
    static let empty = DeliveredList(sorted: [])

    /// A list already sorted.
    private init(sorted: [NotificationIdentifier]) {
        identifiers = sorted
    }

    /// The identifier at `position`, absent past the end.
    func identifier(at position: Int) -> NotificationIdentifier? {
        identifiers.indices.contains(position) ? identifiers[position] : nil
    }

    /// Whether `identifier` is listed (binary search).
    func contains(_ identifier: NotificationIdentifier) -> Bool {
        var low = 0
        var high = identifiers.count
        while low < high {
            let middle = low + (high - low) / 2
            if Self.precedes(identifiers[middle], identifier) {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return identifiers.indices.contains(low) && identifiers[low] == identifier
    }

    /// Byte order of the identifiers' UTF-8, which is SQLite's `BINARY` collation.
    static func precedes(_ lhs: NotificationIdentifier, _ rhs: NotificationIdentifier) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
}

/// One live row of `LivePage`, in identifier order.
struct LiveRowText: Sendable, SQLRowDecodable {
    /// The identifier.
    let identifier: NotificationIdentifier
    /// Whether the OS was given the current revision.
    let state: LiveState
    /// The row's revision.
    let revision: Int64
    /// Whether the OS was ever given a revision, and by which build.
    let addition: LiveAddition

    /// Decodes the columns of `LivePage`; a state other than `pending` or `delivered`, or an unknown addition code,
    /// is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        identifier = try LiveColumns.identifier(row)
        switch try row.code(PresentedState.self, 1) {
        case .pending: state = .pending
        case .delivered: state = .delivered
        case .withdrawn, .dismissed, .rejected: throw row.failure(1, .outOfRange)
        }
        revision = try row.int64(2)
        addition = try LiveColumns.addition(row, 3)
    }
}

/// One pending row of `PendingPage`, in pass order.
struct PendingRowText: Sendable, SQLRowDecodable {
    /// The identifier.
    let identifier: NotificationIdentifier
    /// The row's revision.
    let revision: Int64
    /// Whether the OS was ever given a revision, and by which build.
    let addition: LiveAddition
    /// `decision_seq`, the page cursor.
    let decisionSeq: Int64

    /// Decodes the columns of `PendingPage`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        identifier = try LiveColumns.identifier(row)
        revision = try row.int64(1)
        addition = try LiveColumns.addition(row, 2)
        decisionSeq = try row.int64(3)
    }
}

/// The live states of a presented row.
package enum LiveState: Sendable, Equatable {
    /// Decided and not yet given to the OS at this revision.
    case pending
    /// The OS was given this revision.
    case delivered
}

/// Whether the OS was ever given a revision of a row (`added_revision`).
package enum LiveAddition: Sendable, Equatable {
    /// Never: a first present.
    case never
    /// A revision was added by this build.
    case added(by: AddingBuild)
}

/// Which build added a row's last added revision (`added_build`), compared in SQL with the running build so a pass
/// does not copy every row's build bytes.
package enum AddingBuild: Sendable, Equatable {
    /// The running build.
    case running
    /// Another build: under `codeIdentityBoundList` its notifications are not in this build's list (PN 1.8.5).
    case another
}

/// Reads every live row a page at a time in identifier order, the primary key's (no sort), binding the running
/// build's ID so the addition column says whether this build made the last add.
enum LivePage: StoreQuery {
    /// The first page.
    case first

    /// The running build's `FabricBuildID`, and the page size.
    typealias Bindings = Parameters<[UInt8], Int64>
    /// One row.
    typealias Row = LiveRowText

    /// The SQL; the addition codes are those `LiveColumns.addition` decodes.
    var sql: StaticString {
        """
        SELECT identifier, state, revision, CASE WHEN added_revision IS NULL THEN 0 WHEN added_build = ?1 THEN 1 ELSE 2 END
        FROM notify_presented WHERE state IN (1, 2) ORDER BY identifier LIMIT ?2
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// The page of live rows after an identifier, in identifier order.
enum LiveNextPage: StoreQuery {
    /// After an identifier.
    case after

    /// The running build's `FabricBuildID`, the previous page's last identifier, and the page size.
    typealias Bindings = Parameters<[UInt8], String, Int64>
    /// One row.
    typealias Row = LiveRowText

    /// The SQL, the columns of `LivePage`.
    var sql: StaticString {
        """
        SELECT identifier, state, revision, CASE WHEN added_revision IS NULL THEN 0 WHEN added_build = ?1 THEN 1 ELSE 2 END
        FROM notify_presented WHERE identifier > ?2 AND state IN (1, 2) ORDER BY identifier LIMIT ?3
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads one lane's pending rows a page at a time in decision order, through `notify_presented_pending` (no sort).
enum PendingPage: StoreQuery {
    /// The lane's first page.
    case first

    /// The running build's `FabricBuildID`, the lane, and the page size.
    typealias Bindings = Parameters<[UInt8], PresentLane, Int64>
    /// One row.
    typealias Row = PendingRowText

    /// The SQL; the addition codes are those `LiveColumns.addition` decodes.
    var sql: StaticString {
        """
        SELECT identifier, revision, CASE WHEN added_revision IS NULL THEN 0 WHEN added_build = ?1 THEN 1 ELSE 2 END, decision_seq
        FROM notify_presented WHERE state = 1 AND lane = ?2 ORDER BY decision_seq, identifier LIMIT ?3
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// The page of one lane's pending rows after a row, in decision order.
enum PendingNextPage: StoreQuery {
    /// After a row.
    case after

    /// The running build's `FabricBuildID`, the lane, the previous page's last decision and identifier, and the page
    /// size.
    typealias Bindings = Parameters<[UInt8], PresentLane, Int64, String, Int64>
    /// One row.
    typealias Row = PendingRowText

    /// The SQL, the columns of `PendingPage`.
    var sql: StaticString {
        """
        SELECT identifier, revision, CASE WHEN added_revision IS NULL THEN 0 WHEN added_build = ?1 THEN 1 ELSE 2 END, decision_seq
        FROM notify_presented WHERE state = 1 AND lane = ?2 AND (decision_seq, identifier) > (?3, ?4)
        ORDER BY decision_seq, identifier LIMIT ?5
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Column decoding shared by the live queries.
private enum LiveColumns {
    /// The identifier in column 0.
    static func identifier(_ row: borrowing RowCursor) throws(StoreFailure) -> NotificationIdentifier {
        do {
            return try NotificationIdentifier(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }

    /// The addition code in `column`: 0 never added, 1 added by the running build, 2 by another.
    static func addition(_ row: borrowing RowCursor, _ column: Int32) throws(StoreFailure) -> LiveAddition {
        switch try row.int64(column) {
        case 0: .never
        case 1: .added(by: .running)
        case 2: .added(by: .another)
        case let code: throw row.failure(column, .unknownCode(code))
        }
    }
}
