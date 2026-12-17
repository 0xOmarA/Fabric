import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestTime
import Foundation

/// Compare the settled tasks, deadlines, locks, leases and table sizes left after a handover.
struct MemberResidue: Sendable, Equatable {
    let liveTasks: Int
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
            liveTasks: liveTasks(of: member),
            sleepers: sleepers(of: member.time),
            rows: rows,
            heldLocks: member.scope.heldLocks,
            currentLeases: leases.filter { $0.standing == .current }.count,
            leaseSurvivors: leases.filter { $0.standing == .ended && !$0.alive.isEmpty }.map {
                "\($0.generation.value): \($0.alive.joined(separator: ", "))"
            })
    }

    static func liveTasks(of member: RigHost) -> Int {
        member.time.activity.snapshot?.live ?? 0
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
        var found = moves(rows, earlier.rows, "rows")
        if liveTasks != earlier.liveTasks {
            found.append("live tasks: \(earlier.liveTasks) -> \(liveTasks)")
        }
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
