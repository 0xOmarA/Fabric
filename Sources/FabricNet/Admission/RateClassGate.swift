import FabricAPI
import FabricCore
internal import Synchronization

/// Concurrency slots per account (or anonymous homeserver) and rate class, the last admission step
/// (ES 1.3.5).
///
/// A `Mutex`-guarded class, not actor state, because an exchange returns its slot from the transport's
/// completion callback the moment the answer is in, even when every caller has already left. A slot wait is a
/// tracked wait (backbone 3.7): the waiter is idle while it waits, and the release that grants it counts it busy before
/// resuming it, whatever thread the release runs on. Waiters are
/// resumed in the class's order: priority then arrival for most classes, arrival only for maintenance and
/// authentication. Media favors the latest interest of each priority and has two slots
/// that only prefetches use and only while no visible download waits. Pagination keeps its
/// last slot for a visible page or an explicit action such as following a message link.
/// Media keeps the last main download slot for an explicit action like opening a photo.
final class RateClassGate: Sendable {
    /// A long poll, a history page and two pairs of read markers can fill a
    /// six-connection HTTP/1 pool. Give already admitted requests room to
    /// start without making URLSession a second scheduler. No connections
    /// are opened in advance. The per-account class limits still apply.
    static func connections(for session: SessionKind) -> Int {
        SlotPool.capacity(for: session)
    }

    /// Pools by key.
    private let pools = Mutex<[SlotKey: SlotPool]>([:])
    /// The next ticket number, shared by every pool.
    ///
    /// Gate-wide rather than per pool because an idle pool is dropped, and a ticket can be issued before its
    /// pool goes idle while its caller arrives only afterwards, in a fresh pool. A per-pool counter would
    /// then hand the same number to a later request while the first still holds a slot, and the two would
    /// share one entry of the running set. A 64-bit counter never wraps in practice.
    private let nextTicket = Atomic<Int>(0)
    /// Moves when a caller enters or leaves a slot queue.
    let queueChanges = WakeSignal()

    /// An empty gate.
    init() {}

    /// Waits for a slot of `key`; throws when the task is cancelled first.
    func acquire(
        _ key: SlotKey, priority: RequestPriority, opening: DownloadOpening? = nil
    ) async throws(CancellationError) -> SlotGrant {
        try await wait(for: issueTicket(key), priority: priority, opening: opening)
    }

    /// A ticket for `key`, numbered after every ticket issued before it by any pool.
    ///
    /// The first half of `acquire`, separate so tests can interleave a release between issue and arrival.
    func issueTicket(_ key: SlotKey) -> SlotTicket {
        SlotTicket(key: key, number: nextTicket.wrappingAdd(1, ordering: .relaxed).oldValue)
    }

    /// Waits for a slot with `ticket`; throws when the task is cancelled first.
    ///
    /// The second half of `acquire`: the waiter arrives at its pool, created afresh when it was dropped since
    /// the ticket was issued.
    func wait(
        for ticket: SlotTicket, priority: RequestPriority, opening: DownloadOpening? = nil
    ) async throws(CancellationError) -> SlotGrant {
        let key = ticket.key
        let result = await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<SlotWaitResult, Never>) in
                let immediate = pools.withLock { pools in
                    pools[key, default: SlotPool(key: key)].arrive(
                        SlotWaiter(ticket: ticket.number, priority: priority, resumer: resumer),
                        state: Task.isCancelled ? .cancelled : .live)
                }
                if let immediate {
                    resumer.resume(returning: immediate)
                } else {
                    if key.rateClass == .mediaDownload, priority < .userInitiated {
                        opening?.whenPromoted { [weak self] in self?.promote(ticket, to: $0) }
                    }
                    queueChanges.notify()
                }
            }
        } onCancel: {
            let removed = pools.withLock { pools in pools[key]?.withdraw(ticket.number) }
            if removed != nil {
                queueChanges.notify()
            }
            removed?.resume(returning: .cancelled)
        }
        switch result {
        case .granted(let grant): return grant
        case .cancelled: throw CancellationError()
        }
    }

    /// Returns a slot and starts the waiters it makes eligible.
    func release(_ grant: SlotGrant) {
        let started = pools.withLock { pools -> [GrantedWaiter] in
            guard var pool = pools[grant.key] else {
                return []
            }
            let started = pool.release(grant)
            pools[grant.key] = pool.isIdle ? nil : pool
            return started
        }
        resume(started)
    }

    /// An open races with cancellation or a grant. Only a ticket still in the queue can move.
    private func promote(_ ticket: SlotTicket, to priority: RequestPriority) {
        let started = pools.withLock { $0[ticket.key]?.promote(ticket.number, to: priority) ?? [] }
        resume(started)
    }

    private func resume(_ started: [GrantedWaiter]) {
        if !started.isEmpty {
            queueChanges.notify()
        }
        started.forEach { $0.resumer.resume(returning: .granted($0.grant)) }
    }

    /// The slots of `key` in use, for tests.
    func running(_ key: SlotKey) -> Int {
        pools.withLock { $0[key]?.runningCount ?? 0 }
    }

    /// The callers waiting to take a slot of `key`.
    func queued(_ key: SlotKey) -> Int {
        pools.withLock { $0[key]?.queuedCount ?? 0 }
    }
}

/// Which pool a request takes a slot from.
struct SlotKey: Sendable, Hashable {
    /// The account or anonymous homeserver.
    let scope: RequestScope
    /// The endpoint's rate class.
    let rateClass: RateClass
}

/// A ticket issued for a pool whose caller has not arrived yet.
struct SlotTicket: Sendable, Hashable {
    /// The pool the caller will arrive at.
    let key: SlotKey
    /// The ticket's number, unique across the gate and increasing in issue order.
    let number: Int
}

/// A held slot; returning it twice is harmless.
struct SlotGrant: Sendable, Hashable {
    /// The pool.
    let key: SlotKey
    /// The ticket it was granted to.
    let ticket: Int
    /// Whether it is one of the media-download prefetch slots.
    let lane: SlotLane
}

/// The two lanes of the media-download pool.
enum SlotLane: Sendable, Hashable {
    /// The pool's main slots.
    case main
    /// The media-download slots reserved for prefetches.
    case prefetch
}

/// How a slot wait ended.
private enum SlotWaitResult: Sendable {
    /// The slot is held.
    case granted(SlotGrant)
    /// The task was cancelled first.
    case cancelled
}

/// Whether the arriving task was already cancelled when it reached the pool.
///
/// The cancellation handler can run before the waiter arrives; `RateClassGate.wait(for:priority:)` samples
/// `Task.isCancelled` while it registers the wait, so a cancelled task never takes a slot it will not use.
private enum ArrivalState {
    /// The task is still running and competes for a slot.
    case live
    /// The task was cancelled before it arrived and leaves at once.
    case cancelled
}

/// Who is asking for a free lane, which decides whether queued waiters come first.
///
/// A newcomer must not overtake a waiter already queued at its priority or higher, while a waiter
/// picked by `SlotPool.nextEligible()` at release time is itself the head of the queue.
private enum SlotRequester {
    /// A request arriving now, which yields to queued waiters.
    case newcomer
    /// A queued waiter being granted on release, which ignores the queue it heads.
    case queuedWaiter
}

/// A request waiting for a slot.
private struct SlotWaiter {
    /// Its ticket, also its arrival order.
    let ticket: Int
    /// Its priority.
    var priority: RequestPriority
    /// How to start it: a tracked wait, counted busy again by whichever task grants or withdraws it.
    let resumer: TrackedResumer<SlotWaitResult, Never>
}

/// A waiter that was granted a slot by a release.
private struct GrantedWaiter {
    let grant: SlotGrant
    /// How to start it.
    let resumer: TrackedResumer<SlotWaitResult, Never>
}

/// One pool's slots and queue.
private struct SlotPool {
    /// The scope and class the pool serves.
    let key: SlotKey
    /// Tickets holding main slots.
    private var mainRunning: Set<Int> = []
    /// Tickets holding prefetch slots (media downloads only).
    private var prefetchRunning: Set<Int> = []
    /// Waiting requests.
    private var waiters: [SlotWaiter] = []
    /// Tickets cancelled before they arrived.
    private var withdrawn: Set<Int> = []

    /// A pool for `key`.
    init(key: SlotKey) {
        self.key = key
    }

    /// The class the pool serves.
    private var rateClass: RateClass { key.rateClass }

    var runningCount: Int { mainRunning.count + prefetchRunning.count }

    /// Callers still queued for a slot.
    var queuedCount: Int { waiters.count }

    /// Whether the pool holds nothing and can be dropped.
    var isIdle: Bool { mainRunning.isEmpty && prefetchRunning.isEmpty && waiters.isEmpty && withdrawn.isEmpty }

    /// A request arrives: granted at once when a slot is free for it, otherwise queued.
    mutating func arrive(_ waiter: SlotWaiter, state: ArrivalState) -> SlotWaitResult? {
        let withdrawnEarlier = withdrawn.remove(waiter.ticket) != nil
        switch state {
        case .cancelled:
            return .cancelled
        case .live where withdrawnEarlier:
            return .cancelled
        case .live:
            break
        }
        if let lane = freeLane(for: waiter.priority, requester: .newcomer) {
            return .granted(take(lane, ticket: waiter.ticket))
        }
        waiters.append(waiter)
        return nil
    }

    /// A waiter's task was cancelled: its resumer, or a note when it has not arrived yet.
    mutating func withdraw(_ ticket: Int) -> TrackedResumer<SlotWaitResult, Never>? {
        guard let index = waiters.firstIndex(where: { $0.ticket == ticket }) else {
            if !mainRunning.contains(ticket) && !prefetchRunning.contains(ticket) {
                withdrawn.insert(ticket)
            }
            return nil
        }
        return waiters.remove(at: index).resumer
    }

    /// Frees `grant`'s slot and grants every waiter that now fits, in the pool's order.
    mutating func release(_ grant: SlotGrant) -> [GrantedWaiter] {
        mainRunning.remove(grant.ticket)
        prefetchRunning.remove(grant.ticket)
        return startEligible()
    }

    /// Opening a queued tile can use the last main slot immediately.
    mutating func promote(_ ticket: Int, to priority: RequestPriority) -> [GrantedWaiter] {
        guard let index = waiters.firstIndex(where: { $0.ticket == ticket }) else { return [] }
        guard priority > waiters[index].priority else { return [] }
        waiters[index].priority = priority
        return startEligible()
    }

    private mutating func startEligible() -> [GrantedWaiter] {
        var started: [GrantedWaiter] = []
        while let next = nextEligible() {
            let waiter = waiters.remove(at: next.index)
            started.append(GrantedWaiter(grant: take(next.lane, ticket: waiter.ticket), resumer: waiter.resumer))
        }
        return started
    }

    /// Select one winner without sorting the whole queue. While a main download
    /// waits, its prefetch lane stays closed, including to a lower-priority request.
    private func nextEligible() -> EligibleWaiter? {
        let media = rateClass == .mediaDownload
        let mainWaiting = media && waiters.contains { $0.priority != .prefetch }
        let candidates = waiters.indices.lazy.filter { !mainWaiting || waiters[$0].priority != .prefetch }
        guard let index = candidates.min(by: { before(waiters[$0], waiters[$1]) }),
            let lane = freeLane(for: waiters[index].priority, requester: .queuedWaiter)
        else { return nil }
        return EligibleWaiter(index: index, lane: lane)
    }

    private func before(_ lhs: SlotWaiter, _ rhs: SlotWaiter) -> Bool {
        switch rateClass {
        case .maintenance, .authentication, .mediaUpload:
            return lhs.ticket < rhs.ticket
        case .sync, .send, .pagination, .fetch, .keys, .mediaDownload:
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return rateClass == .mediaDownload ? lhs.ticket > rhs.ticket : lhs.ticket < rhs.ticket
        }
    }

    /// The lane a request of `priority` may take now, if any. A newcomer also yields to a non-prefetch waiter
    /// queued for the main lane.
    private func freeLane(for priority: RequestPriority, requester: SlotRequester) -> SlotLane? {
        let capacity = Self.mainCapacity(of: rateClass)
        if rateClass == .mediaDownload, priority == .prefetch {
            let visibleWaiting = waiters.contains { $0.priority != .prefetch }
            return prefetchRunning.count < Self.prefetchCapacity && !visibleWaiting ? .prefetch : nil
        }
        // Notification fills and history sync have independent budgets. Keep room for
        // a visible page. A gallery full of thumbnails must also leave room for an open.
        let reserve = (rateClass == .pagination && priority < .visible)
            || (rateClass == .mediaDownload && priority < .userInitiated)
        guard mainRunning.count < capacity - (reserve ? 1 : 0) else { return nil }
        if case .newcomer = requester, waiters.contains(where: { $0.priority >= priority }) {
            return nil
        }
        return .main
    }

    private mutating func take(_ lane: SlotLane, ticket: Int) -> SlotGrant {
        switch lane {
        case .main: mainRunning.insert(ticket)
        case .prefetch: prefetchRunning.insert(ticket)
        }
        return SlotGrant(key: key, ticket: ticket, lane: lane)
    }

    /// The main slots of a class (ES 1.3.5).
    private static func mainCapacity(of rateClass: RateClass) -> Int {
        switch rateClass {
        case .sync, .authentication: 1
        case .send, .fetch, .mediaDownload: 6
        case .pagination, .keys: 4
        case .maintenance, .mediaUpload: 2
        }
    }

    /// The media-download slots reserved for prefetches.
    private static let prefetchCapacity = 2

    static func capacity(for session: SessionKind) -> Int {
        let main = RateClass.allCases.filter { $0.session == session }.reduce(0) { $0 + mainCapacity(of: $1) }
        return session == .transfer ? main + prefetchCapacity : main
    }
}

/// A waiter that fits a free slot.
private struct EligibleWaiter {
    /// Its index in the queue.
    let index: Int
    let lane: SlotLane
}
