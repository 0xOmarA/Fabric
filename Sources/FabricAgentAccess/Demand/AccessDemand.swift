package import FabricCore
package import FabricStore
package import FabricWork
internal import Foundation
internal import os

/// The accounts agent work demands now (agent access 2.4), published to `ServingStanding` as its `demand` input, so an
/// agent serving on demand owns exactly those accounts, silently. An account is demanded while any of these holds:
///
/// - an approved client made a call for it in the last 120 seconds;
/// - a hold covers it (a pending `wait_for_events`, a resource subscription or a channel connection, W12.7d);
/// - one of its agent-origin operations is `queued`, `running`, or `waiting` for anything but the user, by its kind's
///   registered status read through `OperationStatusReader`.
///
/// An operation that waits for the user (`needsUser`, or `waiting(for_you_in_fabric)`) or is final demands nothing, so
/// a request nobody answers never keeps the agent syncing. The operation rule is read again at each coalesced wakeup of
/// the account's change source, so a status change that arrives over sync updates the set without a timer; the only
/// timer is the end of a call's 120 seconds, on the injected clock. A merely connected client demands nothing.
///
/// ```swift
/// let demand = AccessDemand(time: time, operations: source, sink: lifecycle)
/// await demand.follow([alice, bob])
/// await demand.called([alice])
/// ```
package actor AccessDemand {
    /// How long a call demands its account (2.4).
    package static let callWindow: Duration = .seconds(120)

    /// The clocks: the tracked activity the watches and the timer run in.
    private let time: TimeSource
    /// The continuous clock the call windows run on, opened once so a window's end is an instant the timer sleeps
    /// until: a timer that registers its sleep late still wakes when the window ends, not a window's length later.
    private let clock: OpenedClock
    /// Where the operation rule reads statuses and wakeups.
    private let operations: any DemandOperationsSource
    /// Where the demanded set goes.
    private let sink: any AccessDemandSink
    /// The end of each account's call window.
    private var calls: [AccountKey: ClockReading] = [:]
    /// The holds per account.
    private var holds: [AccountKey: Set<DemandHold>] = [:]
    /// The accounts whose agent operations demand them now.
    private var operating: Set<AccountKey> = []
    /// The watch of each followed account.
    private var watches: [AccountKey: Task<Void, Never>] = [:]
    /// The task that ends call windows.
    private var timer: Task<Void, Never>?
    /// The set published last.
    private var published: Set<AccountKey> = []

    /// Demand on `time`, reading operations from `operations` and publishing to `sink`.
    package init(time: TimeSource, operations: any DemandOperationsSource, sink: any AccessDemandSink) {
        self.time = time
        clock = OpenedClock.continuous(of: time)
        self.operations = operations
        self.sink = sink
    }

    /// The accounts demanded now.
    package var demanded: Set<AccountKey> {
        let now = clock.now
        let calling = Set(calls.filter { $0.value > now }.keys)
        let holding = Set(holds.filter { !$0.value.isEmpty }.keys)
        return calling.union(holding).union(operating)
    }

    /// Follows the operation rule of exactly `accounts` (the granted accounts): a watch starts for each new one and
    /// stops for each that left, whose operation demand ends with it.
    package func follow(_ accounts: Set<AccountKey>) async {
        for (account, watch) in watches where !accounts.contains(account) {
            watch.cancel()
            watches[account] = nil
            operating.remove(account)
        }
        for account in accounts where watches[account] == nil {
            let changes = operations.changes(of: account)
            watches[account] = time.activity.root("access.demand.watch") { [weak self] in
                await self?.read(account)
                for await _ in changes {
                    guard !Task.isCancelled else {
                        return
                    }
                    await self?.read(account)
                }
            }
        }
        await publish()
    }

    /// A call made for `accounts`: each is demanded for the next 120 seconds.
    package func called(_ accounts: [AccountKey]) async {
        let end = clock.now.advanced(by: Self.callWindow)
        for account in accounts {
            calls[account] = end
        }
        scheduleTimer()
        await publish()
    }

    /// Holds `account` until `release(_:)` (a pending wait, a subscription, a channel connection).
    package func hold(_ account: AccountKey) async -> DemandHold {
        let hold = DemandHold(account: account, id: UUID())
        holds[account, default: []].insert(hold)
        await publish()
        return hold
    }

    /// Ends `hold`.
    package func release(_ hold: DemandHold) async {
        holds[hold.account]?.remove(hold)
        await publish()
    }

    /// Stops every watch and the timer.
    package func stop() {
        for watch in watches.values {
            watch.cancel()
        }
        watches = [:]
        timer?.cancel()
        timer = nil
    }

    /// Reads the operation rule of `account` once. A reading that lands after the account stopped being followed (its
    /// watch cancelled by `follow`, also when the account was followed again meanwhile under a new watch) is dropped:
    /// applying it would demand an account taken away from programs, which nothing would release again.
    private func read(_ account: AccountKey) async {
        guard watches[account] != nil else {
            return
        }
        do {
            let statuses = try await operations.statuses(of: account)
            guard !Task.isCancelled, watches[account] != nil else {
                return
            }
            if statuses.contains(where: \.demandsItsAccount) {
                operating.insert(account)
            } else {
                operating.remove(account)
            }
        } catch {
            // An unreadable store keeps the last reading: dropping demand would stop sync under a running operation.
            Log.agentAccess.error("the operation demand of an account could not be read; the last reading stands")
        }
        await publish()
    }

    /// Starts the task that ends call windows, unless one runs.
    private func scheduleTimer() {
        guard timer == nil else {
            return
        }
        let clock = clock
        timer = time.activity.root("access.demand.calls") { [weak self] in
            while let end = await self?.nextCallEnd() {
                do {
                    try await clock.sleep(until: end)
                } catch {
                    return
                }
                await self?.publish()
            }
            await self?.timerEnded()
        }
    }

    /// When the next open call window ends, or `nil` when none is open. The timer sleeps until that instant rather than
    /// for the distance to it, so the clock moving between this read and the sleep's registration cannot push the
    /// wake past the window's end.
    private func nextCallEnd() -> ClockReading? {
        let now = clock.now
        calls = calls.filter { $0.value > now }
        return calls.values.min()
    }

    /// Records that the timer ended, so the next call starts one.
    private func timerEnded() {
        timer = nil
        if !calls.isEmpty {
            scheduleTimer()
        }
    }

    /// Publishes the demanded set when it changed.
    private func publish() async {
        let current = demanded
        guard current != published else {
            return
        }
        published = current
        await sink.publish(current)
    }
}

/// One hold on an account's demand (a pending wait, a subscription, a channel connection).
package struct DemandHold: Sendable, Hashable {
    /// The held account.
    package let account: AccountKey
    /// The hold's identity.
    let id: UUID
}

/// Where the operation rule reads (agent access 2.4): the statuses of an account's agent-origin operations that are
/// not final, through `OperationStatusReader` (the inbox's queued commands and the live intents' kind statuses), and the
/// account's coalesced change wakeups. The agent's composition backs it with the account's readers, inbox and
/// `CommitWait` (W12.7e).
package protocol DemandOperationsSource: Sendable {
    /// The statuses of `account`'s agent-origin operations that are not final.
    func statuses(of account: AccountKey) async throws(StoreFailure) -> [KindStatus]
    /// A coalesced wakeup at every commit of `account`'s store or inbox, from now on.
    func changes(of account: AccountKey) -> TrackedStream<Void>
}

/// Where the demanded set goes: the serving lifecycle, which feeds it to `ServingStanding.apply(.demand(_:))` and moves
/// to the plan that answers.
package protocol AccessDemandSink: Sendable {
    /// The accounts demanded now.
    func publish(_ demanded: Set<AccountKey>) async
}

/// The operation rule of 2.4.
extension KindStatus {
    /// Whether an operation in this status demands its account (2.4): queued, running, or waiting for anything but the
    /// user.
    var demandsItsAccount: Bool {
        switch self {
        case .queued, .running: true
        case .waiting(let reason): reason != .forYouInFabric
        case .needsUser, .succeeded, .failed, .cancelled: false
        }
    }
}
