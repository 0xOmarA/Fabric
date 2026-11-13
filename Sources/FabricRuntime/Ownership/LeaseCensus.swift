package import FabricCore
internal import Synchronization
internal import os

/// Lease-scoped teardown checked by weak references (PN 1.15, MP14; PN-S28): every lease's owner components are
/// enrolled when the lease starts, held only weakly, and must all be gone once the lease ended. A component that
/// outlives its lease is the agent's leak class (memory that grows with every handover), so the census names it: the
/// runtime's safety pass logs a fault for each lease that ended before the previous pass and still has a live component
/// (one pass of grace covers a component released a moment after the lease's run returned), and `FabricHost`'s
/// `leases` control line reports the census to the system tests at any moment.
///
/// ```swift
/// census.enroll(runtime)
/// let end = await runtime.run { state in await coordinator.set(state, for: key) }
/// census.ended(runtime.account, generation: runtime.generation)
/// ```
package final class LeaseCensus: Sendable {
    /// The leases watched, oldest first. Every change goes through `changeLeases`, which keeps `tracked` at its size.
    private let leases = Mutex<[CensusLease]>([])
    /// The leases watched now, in the composition's resource census (`leases.tracked`, backbone 6.4): an ended lease
    /// whose components are all gone leaves at the next enrolment or audit, so handovers that leave nothing behind
    /// return the count to the leases still running.
    private let tracked: LiveCounter

    /// An empty census counting its leases in `resources`.
    package init(resources: ResourceCensus = .standalone()) {
        tracked = resources.counter(CensusName("leases.tracked"))
    }

    /// The census is gone with every lease it watched.
    deinit {
        tracked.moved(from: leases.withLock(\.count), to: 0)
    }

    /// Starts watching the owner components of `runtime`'s lease; drops ended leases whose components are all gone.
    func enroll(_ runtime: AccountRuntime) {
        enroll(CensusLease(account: runtime.account, generation: runtime.generation, components: runtime.censusComponents))
    }

    /// Starts watching `lease`; drops ended leases whose components are all gone.
    func enroll(_ lease: CensusLease) {
        changeLeases { leases in
            leases.removeAll { $0.phase != .current && $0.alive.isEmpty }
            leases.append(lease)
        }
    }

    /// Records that the lease of `account` at `generation` ended: from now on each of its components should be gone.
    func ended(_ account: AccountKey, generation: OwnershipGeneration) {
        leases.withLock { leases in
            for index in leases.indices where leases[index].account == account && leases[index].generation == generation {
                leases[index].phase = .ended
            }
        }
    }

    /// Every lease watched, with the components of each still alive.
    package func snapshot() -> [LeaseRecord] {
        leases.withLock { leases in
            leases.map(\.record)
        }
    }

    /// The safety pass's check: drops ended leases whose components are all gone, logs a fault naming the live
    /// components of each lease that had already ended at the previous audit, and returns those leases (each reported
    /// once; a reported lease stays in the census while a component lives, so the `leases` control line still shows it).
    @discardableResult
    package func audit() -> [LeaseRecord] {
        let reported = changeLeases { leases in
            var reported: [LeaseRecord] = []
            leases.removeAll { $0.phase != .current && $0.alive.isEmpty }
            for index in leases.indices {
                switch leases[index].phase {
                case .current, .reported:
                    break
                case .ended:
                    leases[index].phase = .endedBeforeAudit
                case .endedBeforeAudit:
                    leases[index].phase = .reported
                    reported.append(leases[index].record)
                }
            }
            return reported
        }
        for lease in reported {
            let components = lease.alive.joined(separator: ", ")
            Log.ownership.fault(
                "owner components outlived their lease: account \(lease.account.rawValue, privacy: .private(mask: .hash)) generation \(lease.generation.value, privacy: .public): \(components, privacy: .public)")
        }
        return reported
    }

    /// Applies `change` to the watched leases and moves `tracked` with their number.
    private func changeLeases<Value>(_ change: (inout [CensusLease]) -> Value) -> Value {
        leases.withLock { leases in
            let before = leases.count
            let value = change(&leases)
            tracked.moved(from: before, to: leases.count)
            return value
        }
    }
}

extension AccountRuntime {
    /// The lease's reference-type owner components, each named for the census: the runtime itself and every part
    /// `OwnerParts.build` and `start` created for this lease.
    nonisolated var censusComponents: [CensusComponent] {
        var components = [
            CensusComponent("accountRuntime", self), CensusComponent("writer", owner.writer), CensusComponent("changeFeed", owner.feed),
            CensusComponent("custodyMirror", owner.mirror), CensusComponent("gateCustody", owner.custody), CensusComponent("syncStop", owner.stop),
            CensusComponent("syncStops", owner.stops), CensusComponent("watchdog", owner.watchdog), CensusComponent("freshness", owner.freshness),
            CensusComponent("reconciler", owner.reconciler),
            CensusComponent("ledgerDeadlines", owner.ledgerDeadlines), CensusComponent("verificationDeadlines", owner.verificationDeadlines),
            CensusComponent("importer", owner.importer), CensusComponent("importTrigger", owner.importTrigger),
            CensusComponent("importWakeups", owner.importWakeups), CensusComponent("drainWakeups", owner.drainWakeups),
            CensusComponent("refreshMoments", owner.refreshMoments), CensusComponent("firstSegments", owner.firstSegments),
            CensusComponent("workConditions", owner.conditions),
        ]
        if case .running(let refresher) = owner.refresher {
            components.append(CensusComponent("tokenRefresher", refresher))
        }
        return components
    }
}

/// One lease as the census reports it.
package struct LeaseRecord: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The lease's generation.
    package let generation: OwnershipGeneration
    /// Whether the lease still runs.
    package let standing: LeaseStanding
    /// The names of its components still alive, in enrolment order.
    package let alive: [String]
}

/// Whether a watched lease still runs.
package enum LeaseStanding: Sendable, Equatable {
    /// The lease runs; its components are expected alive.
    case current
    /// The lease ended; every component should be gone.
    case ended
}

/// One lease the census watches.
struct CensusLease: Sendable {
    /// The account.
    let account: AccountKey
    /// The lease's generation.
    let generation: OwnershipGeneration
    /// Its components, held weakly.
    let components: [CensusComponent]
    /// Where the lease is in its life and in the census's audits.
    var phase = CensusPhase.current

    /// The names of the components still alive.
    var alive: [String] {
        components.filter(\.isAlive).map(\.name)
    }

    /// The lease as reported.
    var record: LeaseRecord {
        LeaseRecord(account: account, generation: generation, standing: phase == .current ? .current : .ended, alive: alive)
    }
}

/// Where a watched lease is in its life and in the census's audits.
enum CensusPhase: Sendable, Equatable {
    /// The lease runs.
    case current
    /// The lease ended after the latest audit.
    case ended
    /// The lease had ended at an earlier audit, which found a component alive.
    case endedBeforeAudit
    /// The lease's surviving components were reported.
    case reported
}

/// One owner component, held weakly under its name.
final class CensusComponent: Sendable {
    /// The component's name in reports.
    let name: String
    /// The component, `nil` once deallocated.
    private weak let object: (any AnyObject & Sendable)?

    /// Watches `object` under `name`.
    init(_ name: String, _ object: any AnyObject & Sendable) {
        self.name = name
        self.object = object
    }

    /// Whether the component is still alive.
    var isAlive: Bool {
        object != nil
    }
}
