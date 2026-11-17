package import FabricCore
internal import FabricStore

/// How long an intent has waited for a connection, for its connectivity bound (`intent_bound`, work schema version 5;
/// `IntentKind.connectivityBound`, DESIGN 3.12.3), kept as a mark: the wait accumulated when the mark was last written
/// and the reading of the bound's clock then.
///
/// The wait is measured on one clock that cannot jump: the machine's continuous clock (`mach_continuous_time`, which
/// counts sleep and never moves when the clock is set), within the boot it was read in. The homeserver's clock and this
/// Mac's wall clock play no part in it within one boot. Across a restart the continuous clock starts again, so the wait
/// is carried: what the mark holds, plus the time from the mark to this boot's start by the wall clock (a Mac switched
/// off counts as waited) only when that time is between zero and a week, plus this boot's continuous time. The time off
/// is never more than the wall clock's time since the act allows, and the wait is never less than the mark's wait and
/// this boot's continuous time, which are certain: a clock set back takes back only the time off, so it never lets an act
/// that really waited the hour go out unheld. A clock set forward across a restart by less than a week counts as time off
/// (the person is asked; the other reading would send something days old unasked, DESIGN 3.12.2).
///
/// | Row | Meaning | Written |
/// |-----|---------|---------|
/// | none | the intent has no bound, ended, or was created by a build or a creator that wrote none | deleted when the intent succeeds, fails or is deleted |
/// | `since_ms` | this Mac's wall clock at the act, the upper check across a restart | at the act: `IntentCreator` (from `IntentWallTime.reading`), Send Now (`IntentControl.reopen`), the engine at the first look at a bounded intent with no row |
/// | `waited_ms`, `boot`, `mono_ms`, `read_ms` | the wait accumulated at the mark, the boot session and the continuous clock's time since boot then, and the wall clock then | at the act (a wait of zero), by the engine at its first look in a boot other than the mark's, and every five minutes while the intent waits for the path (`IntentEngine.markRefresh`); `NULL` in a row of version 4, which the engine's first look gives a wait once |
///
/// After a crash the mark is exact within the same boot (the continuous clock is the machine's, not the process's).
/// Across a restart the time from the last mark to the shutdown is counted from the wall clock with the time off; when
/// the wall clock cannot vouch for it (it moved a week or more, or back), that time is lost, and since the engine writes
/// the mark every five minutes while an intent waits, at most five minutes of the wait are.
package struct IntentBoundMark: Sendable, Equatable {
    /// This Mac's wall clock at the act.
    package let since: ServerInstant
    /// The wait accumulated at the mark; `nil` in a row a version 4 store held, never judged on this clock yet.
    package let waited: Duration?
    /// The continuous clock at the mark; `nil` when the boot session could not be read.
    package let machine: BoundMachineTime?
    /// The wall clock at the mark; `nil` in a row of version 4.
    package let read: ServerInstant?

    /// A mark from its parts.
    package init(since: ServerInstant, waited: Duration?, machine: BoundMachineTime?, read: ServerInstant?) {
        self.since = since
        self.waited = waited
        self.machine = machine
        self.read = read
    }

    /// The mark of an act made at `reading`: nothing waited yet.
    package static func act(at reading: BoundReading) -> IntentBoundMark {
        IntentBoundMark(since: reading.wall, waited: .zero, machine: reading.machine, read: reading.wall)
    }

    /// The act's instant on the mark of an act an older or another build wrote (U-A-1): unknown, the epoch.
    package static let unknownAct = ServerInstant(milliseconds: 0)

    /// The mark of an act an older or another build wrote, imported at `reading`, `waited` already: its act's moment is
    /// unknown (`unknownAct`), which its row reads as "written in an older version of Fabric".
    package static func writtenInOlderVersion(at reading: BoundReading, waited: Duration) -> IntentBoundMark {
        IntentBoundMark(since: unknownAct, waited: waited, machine: reading.machine, read: reading.wall)
    }

    /// Whether an older or another build wrote the act.
    package var isWrittenInOlderVersion: Bool {
        since == Self.unknownAct
    }

    /// The longest time with the Mac off (or Fabric not running) the wall clock may count across a restart: a forward
    /// move of the wall clock longer than this, or any backward move, counts nothing.
    package static let longestTimeOff: Duration = .seconds(7 * 24 * 3_600)
    /// The least time a row of version 4 keeps before its bound once the step gave it a wait, so the upgrade never holds
    /// anything by itself.
    package static let upgradeMargin: Duration = .seconds(300)

    /// How long the intent has waited at `reading`, for a bound of `bound`, and which clock judged it.
    package func waited(at reading: BoundReading, bound: Duration) -> BoundWait {
        guard let waited else {
            // A row of version 4: its instant was read on this Mac's clock or the homeserver's estimate, which may differ
            // by any amount, so the wall clock's time since it counts only up to the margin before the bound.
            let wall = max(.zero, Self.distance(from: since, to: reading.wall))
            return BoundWait(waited: min(wall, max(.zero, bound - Self.upgradeMargin)), judge: .upgraded)
        }
        if let mark = machine, let now = reading.machine, mark.boot == now.boot {
            return BoundWait(waited: waited + max(.zero, now.sinceBoot - mark.sinceBoot), judge: .continuous)
        }
        let thisBoot = reading.machine?.sinceBoot ?? .zero
        let bootStart = reading.wall.advanced(by: .zero - thisBoot)
        let gap = Self.distance(from: read ?? since, to: bootStart)
        let off = gap >= .zero && gap < Self.longestTimeOff ? gap : .zero
        // What is certain: the wait at the mark and this boot's continuous time. The wall clock may take back only the
        // time off it vouched for, never these, so a clock set back before a restart never lets a stale act go unheld.
        let certain = waited + thisBoot
        let carried = certain + off
        let byWall = Self.distance(from: since, to: reading.wall)
        return BoundWait(waited: max(certain, min(carried, byWall)), judge: .acrossRestart(offCounted: off > .zero))
    }

    /// The mark of the same act at `reading`, having waited `waited`: what the engine writes when it judges a mark of
    /// another boot, so later judgements run on this boot's continuous clock.
    package func anchored(at reading: BoundReading, waited: Duration) -> IntentBoundMark {
        IntentBoundMark(since: since, waited: waited, machine: reading.machine, read: reading.wall)
    }

    /// Whether the engine re-marks this mark at `reading`: it is of another boot, of version 4, or unreadable then.
    package func needsAnchor(at reading: BoundReading) -> Bool {
        guard waited != nil, let mark = machine, let now = reading.machine else {
            return true
        }
        return mark.boot != now.boot
    }

    /// The signed time from `start` to `end`.
    private static func distance(from start: ServerInstant, to end: ServerInstant) -> Duration {
        .milliseconds(end.milliseconds.subtractingReportingOverflow(start.milliseconds).partialValue)
    }
}

/// A wait and the clock that judged it.
package struct BoundWait: Sendable, Equatable {
    /// How long it waited.
    package let waited: Duration
    /// Which clock judged it.
    package let judge: BoundJudge

    /// A wait from its parts.
    package init(waited: Duration, judge: BoundJudge) {
        self.waited = waited
        self.judge = judge
    }
}

/// Which clock judged a wait, as the hold's log line says.
package enum BoundJudge: Sendable, Equatable, PublicLogValue {
    /// The machine's continuous clock, within the mark's boot.
    case continuous
    /// Across a restart: the mark's wait, this boot's continuous time and, when it was between zero and a week, the wall
    /// clock's time from the mark to this boot's start.
    case acrossRestart(offCounted: Bool)
    /// A row of version 4, given a wait once from the wall clock, short of the bound by the margin.
    case upgraded

    /// The words of the hold's log line.
    package var description: String {
        switch self {
        case .continuous: "continuous clock"
        case .acrossRestart(offCounted: true): "across a restart, time off counted"
        case .acrossRestart(offCounted: false): "across a restart, time off not counted"
        case .upgraded: "upgraded row"
        }
    }
}

/// One reading of the machine's continuous clock: the boot session and the time since boot.
package struct BoundMachineTime: Sendable, Equatable {
    /// The 16 bytes of `kern.bootsessionuuid`.
    package let boot: [UInt8]
    /// The continuous clock's time since boot, in whole milliseconds as stored.
    package let sinceBoot: Duration

    /// A reading from its parts, kept to whole milliseconds as `mono_ms` stores it.
    package init(boot: [UInt8], sinceBoot: Duration) {
        self.boot = boot
        self.sinceBoot = .milliseconds(Self.milliseconds(of: sinceBoot))
    }

    /// `duration` in whole milliseconds, truncated.
    static func milliseconds(of duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds.multipliedReportingOverflow(by: 1_000).partialValue + parts.attoseconds / 1_000_000_000_000_000
    }
}

/// One reading of the bound's clock: the machine's continuous clock, and this Mac's wall clock for the upper check across
/// a restart.
package struct BoundReading: Sendable, Equatable {
    /// The machine's continuous clock; `nil` when the boot session cannot be read.
    package let machine: BoundMachineTime?
    /// This Mac's wall clock.
    package let wall: ServerInstant

    /// A reading from its parts.
    package init(machine: BoundMachineTime?, wall: ServerInstant) {
        self.machine = machine
        self.wall = wall
    }
}

/// Reads and writes `intent_bound`.
enum IntentBound {
    /// The mark of `id`, `nil` when it has no row.
    static func mark(of id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentBoundMark? {
        try snapshot.query(IntentBoundQuery.byID, id.bytes).first?.mark
    }

    /// The mark of `id`, `nil` when it has no row.
    static func mark(of id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentBoundMark? {
        try txn.query(IntentBoundQuery.byID, id.bytes).first?.mark
    }

    /// Writes `mark` as the mark of `id`.
    static func set(_ mark: IntentBoundMark, for id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            IntentBoundStatement.upsert,
            Parameters(
                id.bytes, mark.since.milliseconds, mark.waited.map(BoundMachineTime.milliseconds(of:)), mark.machine?.boot,
                mark.machine.map { BoundMachineTime.milliseconds(of: $0.sinceBoot) }, mark.read?.milliseconds),
            effect: .bookkeeping)
    }

    /// Deletes the row of `id`.
    static func forget(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IntentBoundDeleteStatement.byID, id.bytes, effect: .bookkeeping)
    }
}

/// What happens to a bounded intent still unsent when its bound passed (`IntentKind.connectivityBound`).
package enum ConnectivityBound: Sendable, Hashable {
    /// The person's act: held for them (`ParkReason.noConnection`) once it waited this long, on the bound's clock from the
    /// act, while no connection was known to work; an intent whose hour passed while the connection worked (it waited
    /// behind a held one, a slow server) goes in order instead.
    case hold(after: Duration)
    /// A notice that means nothing late (typing): dropped once it is this old, whatever the connection, and dropped too
    /// when it was made before this engine started (across a quit or a crash), so it is never sent late.
    case drop(after: Duration)

    /// How long the intent may wait.
    package var length: Duration {
        switch self {
        case .hold(let length), .drop(let length): length
        }
    }

    /// Whether it is a `drop` bound.
    package var isDrop: Bool {
        if case .drop = self { true } else { false }
    }
}

/// The connectivity bounds of the kinds that have one.
package enum ConnectivityBounds {
    /// What the person sends into a room (messages, reactions, edits, deletions): held after an hour without a
    /// connection, so nothing they wrote goes out hours later without them asking again (DESIGN 3.12.3, owner's lead
    /// 2026-11-14).
    package static let personsAct = ConnectivityBound.hold(after: .seconds(3_600))
    /// A typing notice: dropped once it is five seconds old (the composer's own stop follows the last keystroke after five
    /// seconds, and the server shows a typer for ten), and never kept across a quit or a crash.
    package static let typing = ConnectivityBound.drop(after: .seconds(5))
}

/// The clock a connectivity bound is read on (`IntentBoundMark`): the machine's continuous clock in its boot session,
/// with this Mac's wall clock read next to it for the check across a restart. The homeserver's clock plays no part.
///
/// ```swift
/// let clock = IntentWallClock { BoundReading(machine: machineTime(), wall: time.mac.now()) }
/// ```
package struct IntentWallClock: Sendable {
    /// Produces the current reading.
    private let read: @Sendable () -> BoundReading

    /// A clock reading `read`.
    package init(reading read: @escaping @Sendable () -> BoundReading) {
        self.read = read
    }

    /// The boot session of the clocks of a process on a manual clock (tests, tools).
    package static let manualBoot: [UInt8] = Array("fabric.test.boot".utf8)

    /// `time`'s clocks, for a process on a manual clock (tests, tools), where the Mac clock moves only as the continuous
    /// clock moves: the continuous clock in the boot session `boot` is the Mac clock's time since an hour before
    /// `MacClock.reference`, and the wall clock is the Mac clock. Every clock made of one `time` reads the same, whenever
    /// it was made. A test that sets the wall clock apart from the continuous one builds its own.
    package static func mac(of time: TimeSource, boot: [UInt8] = manualBoot) -> IntentWallClock {
        IntentWallClock {
            let wall = time.mac.now()
            let sinceBoot = Duration.milliseconds(wall.milliseconds.subtractingReportingOverflow(manualEpoch).partialValue)
            return BoundReading(machine: BoundMachineTime(boot: boot, sinceBoot: sinceBoot), wall: wall)
        }
    }

    /// Where a manual process's continuous clock reads zero: an hour before `MacClock.reference`.
    private static let manualEpoch = MacClock.reference.milliseconds - 3_600_000

    /// The current reading.
    package func reading() -> BoundReading {
        read()
    }
}

/// The bound clock's reading where intents are created or reopened for the person: the command importer sets it around each
/// command it imports, so `IntentCreator` and `IntentControl.reopen` start a bound at the person's own moment without a
/// clock in every creator. Unset elsewhere; the engine then starts the bound when it first looks.
///
/// ```swift
/// try IntentWallTime.$reading.withValue(wallClock.reading()) { try handler.handle(...) }
/// ```
package enum IntentWallTime {
    /// The bound clock's reading of the current import, `nil` outside one: the act's own moment when its command carries
    /// this build's stamp, else the import's.
    @TaskLocal package static var reading: BoundReading?
    /// Whether the command imported now was written by an older or another build (`InboxStamp`, U-A-1).
    @TaskLocal package static var writtenInOlderVersion = false
}

/// One row of `intent_bound`.
struct IntentBoundRow: Sendable, SQLRowDecodable {
    /// The row's mark.
    let mark: IntentBoundMark

    /// Decodes `since_ms`, `waited_ms`, `boot`, `mono_ms`, `read_ms`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let since = try row.int64(0)
        let waited = try row.optionalInt64(1)
        let boot = try row.optionalBlob(2)
        let mono = try row.optionalInt64(3)
        let read = try row.optionalInt64(4)
        let machine: BoundMachineTime? = if let boot, let mono { BoundMachineTime(boot: boot, sinceBoot: .milliseconds(mono)) } else { nil }
        mark = IntentBoundMark(
            since: ServerInstant(milliseconds: since), waited: waited.map { .milliseconds($0) }, machine: machine,
            read: read.map(ServerInstant.init(milliseconds:)))
    }
}

/// Reads `intent_bound`.
enum IntentBoundQuery: StoreQuery {
    /// The instant of one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// The mark.
    typealias Row = IntentBoundRow

    /// The SQL.
    var sql: StaticString { "SELECT since_ms, waited_ms, boot, mono_ms, read_ms FROM intent_bound WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Writes one row of `intent_bound`.
enum IntentBoundStatement: StoreStatement {
    /// Inserts or replaces one intent's row.
    case upsert

    /// The intent ID and the mark's columns.
    typealias Bindings = Parameters<[UInt8], Int64, Int64?, [UInt8]?, Int64?, Int64?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO intent_bound (intent_id, since_ms, waited_ms, boot, mono_ms, read_ms) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (intent_id) DO UPDATE SET
          since_ms = excluded.since_ms, waited_ms = excluded.waited_ms, boot = excluded.boot, mono_ms = excluded.mono_ms,
          read_ms = excluded.read_ms
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes one row of `intent_bound`.
enum IntentBoundDeleteStatement: StoreStatement {
    /// Deletes one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent_bound WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
