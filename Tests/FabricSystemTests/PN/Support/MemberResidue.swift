import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestTime
import Foundation

/// What a `HostRig` member that owns an account holds at one settled moment, as exact counts (docs/TESTING.md rule 3;
/// backbone 6.4, 9.1; PN 1.15, MP14): the growth checks of PN-S28 and PN-S28c read it after N and 2N handovers or
/// simulated hours and compare the readings for equality, so anything a handover, a poll period or a wake leaves
/// behind shows as a count that moved, never as a footprint.
///
/// - `census`: every measure of the member's `ResourceCensus` (live tasks, the coordinator's in-flight requests and
///   deadline watches, the clock sleepers, SQLite connections, statements outside the caches and cached texts, feed
///   subscriptions, ledger deadlines, held bytes and every counter's imbalances), by its name (`census(of:)`).
/// - `sleepers`: each task parked on the member's clocks, as its label, its clock and its distance from now: the
///   member's armed timers, the idle-wakeup row of backbone 9.1 when the member idles.
/// - `rows`: the rows of every table of the account's store (`StoreRowCensus`, read through the member's readers).
/// - `heldLocks`: the lock files the member holds (`MemberFiles`); its open SQLite files are the census's connections.
/// - `currentLeases` and `leaseSurvivors`: the member's lease census (`LeaseCensus`): leases that run, and leases that
///   ended with an owner component still allocated, each as its generation and the components left.
///
/// ```swift
/// let first = try await MemberResidue.read(agent, account: account.key, rig: rig)
/// for _ in 0..<10 { try await cycle() }
/// #expect(try await MemberResidue.read(agent, account: account.key, rig: rig) == first)
/// ```
struct MemberResidue: Sendable, Equatable {
    /// Every census measure, by its name.
    let census: [String: Int]
    /// Each sleeper as `label on clock in distance`, in the order an advance would wake them.
    let sleepers: [String]
    /// The account store's rows per table.
    let rows: [String: Int]
    /// The lock files held.
    let heldLocks: Int
    /// The leases that run.
    let currentLeases: Int
    /// The leases that ended with a component still allocated, as `generation: components`.
    let leaseSurvivors: [String]

    /// Reads `member`'s residue for `account` once the rig is settled: a read of the member's store is a call straight
    /// into its environment, so it is declared a stimulus and the rig settles again before the other counts are taken.
    static func read(_ member: RigHost, account: AccountKey, rig: HostRig) async throws -> MemberResidue {
        rig.time.stimulus()
        guard case .readers(let readers) = await member.member.runtime.accounts.readers(for: account) else {
            throw ResidueFailure.storeUnreadable(member: member.name)
        }
        let rows = try await StoreRowCensus.rows(of: readers).rows
        try await rig.time.settle()
        let leases = member.member.environment.runtime.census.snapshot()
        return MemberResidue(
            census: census(of: member),
            sleepers: sleepers(of: member.time),
            rows: rows,
            heldLocks: member.files.heldLocks,
            currentLeases: leases.filter { $0.standing == .current }.count,
            leaseSurvivors: leases.filter { $0.standing == .ended && !$0.alive.isEmpty }.map {
                "\($0.generation.value): \($0.alive.joined(separator: ", "))"
            })
    }

    /// `member`'s census by measure name, with its statements read apart from which reader of a pool serves a read
    /// (CR-W13-133): a pool hands each read to its next reader in turn and each reader caches statements by SQL text, so
    /// which reader first prepares a text depends on how the reads of one instant interleave, and `live(sqlite.statements)`
    /// and `live(sqlite.statements.cached)` of a pool of four readers can grow by one in any later minute. Both are
    /// replaced by the statements outside every cache (`live(sqlite.statements) uncached`, their difference); the texts
    /// the caches hold between them (`live(sqlite.statementTexts)`) stay. A statement left behind shows in the first, a
    /// new statement kind in the second, and a cache holds at most one statement per connection and text.
    static func census(of member: RigHost) -> [String: Int] {
        var counts = Dictionary(
            uniqueKeysWithValues: member.member.environment.runtime.resources.snapshot().counts.map { ($0.key.description, $0.value) })
        let statements = counts.removeValue(forKey: "live(sqlite.statements)") ?? 0
        let cached = counts.removeValue(forKey: "live(sqlite.statements.cached)") ?? 0
        counts["live(sqlite.statements) uncached"] = statements - cached
        return counts
    }

    /// The sleepers of `time` as `label on clock in distance`, so two readings at the same phase of a schedule compare
    /// equal whatever the clocks read.
    static func sleepers(of time: ManualTimeSource) -> [String] {
        let continuous = time.continuous.now.offset
        let suspending = time.suspending.now.offset
        return time.sleepers.map { sleeper in
            let now: Duration =
                switch sleeper.clock {
                case .continuous: continuous
                case .suspending: suspending
                }
            return "\(sleeper.label ?? "untracked task") on \(sleeper.clock) in \(sleeper.deadline - now)"
        }
    }

    /// How many rows each table gained since `earlier` (a negative count for one that lost rows), for the tables whose
    /// count moved: what a growth check compares with the exact rows its operations add.
    func rowGrowth(since earlier: MemberResidue) -> [String: Int] {
        Set(rows.keys).union(earlier.rows.keys).reduce(into: [:]) { growth, table in
            let moved = (rows[table] ?? 0) - (earlier.rows[table] ?? 0)
            if moved != 0 {
                growth[table] = moved
            }
        }
    }

    /// The measures and tables that differ from `earlier`, each as `name: before -> after`, for a failure's message.
    func changes(since earlier: MemberResidue) -> [String] {
        func moves(_ now: [String: Int], _ then: [String: Int], _ kind: String) -> [String] {
            Set(now.keys).union(then.keys).sorted().compactMap { key in
                now[key] == then[key] ? nil : "\(kind) \(key): \(then[key] ?? 0) -> \(now[key] ?? 0)"
            }
        }
        var found = moves(census, earlier.census, "census") + moves(rows, earlier.rows, "rows")
        if sleepers != earlier.sleepers {
            found.append("sleepers: \(earlier.sleepers) -> \(sleepers)")
        }
        if heldLocks != earlier.heldLocks {
            found.append("heldLocks: \(earlier.heldLocks) -> \(heldLocks)")
        }
        if currentLeases != earlier.currentLeases || leaseSurvivors != earlier.leaseSurvivors {
            found.append("leases: \(earlier.currentLeases) \(earlier.leaseSurvivors) -> \(currentLeases) \(leaseSurvivors)")
        }
        return found
    }
}

/// Why a residue could not be read.
enum ResidueFailure: Error, Equatable {
    /// The member has no readers for the account's store (it neither owns nor observes it).
    case storeUnreadable(member: String)
}
