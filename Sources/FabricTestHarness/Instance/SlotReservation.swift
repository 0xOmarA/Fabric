internal import Synchronization

/// Pool slots a test took before its time limit started, lent to the instances it starts.
///
/// Swift Testing counts everything inside a test case against the case's `.timeLimit`, so a test that waited
/// in `HarnessPool.acquire()` for other tests' servers to stop spent its own budget on that wait, and on a
/// loaded machine failed although its own work was quick. A reservation moves the wait out: the test's trait
/// takes the slots with `HarnessPool.reserve(_:)` in the scope Swift Testing runs once per test function,
/// outside the time limit of each case, and `run(_:)` makes the reservation the task's current one. Every
/// `TuwunelInstance.start` inside then borrows one of its slots without waiting, and `stop` gives it back for
/// the test's next instance. The slots return to the pool when `run(_:)` ends; a slot still borrowed then (an
/// instance the test leaked) returns when its instance stops.
///
/// A test runs at most as many servers at once as it reserved: one more is refused with
/// `HarnessFailure.reservationExhausted` instead of waiting inside the time limit again.
///
/// ```swift
/// let reservation = try await HarnessPool.shared.reserve(1)
/// try await reservation.run {
///     let instance = try await TuwunelInstance.start()
///     await instance.stop()
/// }
/// ```
package final class SlotReservation: Sendable {
    /// The reservation of the running task, set by `run(_:)` and inherited by the tasks it starts.
    @TaskLocal package static var current: SlotReservation?

    /// How many slots the reservation holds.
    package let size: Int
    /// The slots no instance is borrowing, until `run(_:)` ends.
    private let state: Mutex<ReservationState>

    /// A reservation of `slots`, which the pool already counts as held.
    init(slots: [PoolSlot]) {
        size = slots.count
        state = Mutex(.open(free: slots))
    }

    /// Runs `body` with this reservation as the task's current one, then returns the slots to the pool whatever
    /// `body` did.
    package func run<Value, Failure: Error>(_ body: () async throws(Failure) -> Value) async throws(Failure) -> Value {
        let outcome = await Self.$current.withValue(self) { () async -> Result<Value, Failure> in
            do throws(Failure) {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }
        await close()
        return try outcome.get()
    }

    /// Lends a free slot to a starting instance; fails when the test already runs as many servers as it reserved,
    /// or after `run(_:)` ended.
    func lend() throws(HarnessFailure) -> PoolSlot {
        try state.withLock { state throws(HarnessFailure) -> PoolSlot in
            guard case .open(var free) = state, let slot = free.popLast() else {
                throw .reservationExhausted(reserved: size)
            }
            state = .open(free: free)
            return slot
        }
    }

    /// Takes back the slot of a stopped instance for the test's next one, or returns it to the pool when
    /// `run(_:)` already ended.
    func takeBack(_ slot: PoolSlot) async {
        let unclaimed = state.withLock { state -> PoolSlot? in
            switch state {
            case .open(let free):
                state = .open(free: free + [slot])
                return nil
            case .closed:
                return slot
            }
        }
        await unclaimed?.release()
    }

    /// Ends the reservation and returns the slots no instance is borrowing to the pool.
    private func close() async {
        let free = state.withLock { state -> [PoolSlot] in
            defer { state = .closed }
            switch state {
            case .open(let free):
                return free
            case .closed:
                return []
            }
        }
        for slot in free {
            await slot.release()
        }
    }
}

/// What a `SlotReservation` holds.
private enum ReservationState: Sendable {
    /// The test is running; `free` are the reserved slots no instance is borrowing.
    case open(free: [PoolSlot])
    /// `run(_:)` ended; a slot given back now goes straight to the pool.
    case closed
}

/// Where a `TuwunelInstance`'s slot came from, and so where `stop` puts it back.
enum SlotLease: Sendable {
    /// A slot of the pool, taken by `start` or handed in by its caller; `stop` releases it to the pool.
    case pooled(PoolSlot)
    /// A slot borrowed from the test's reservation; `stop` gives it back to the reservation.
    case reserved(PoolSlot, from: SlotReservation)

    /// The slot of a starting instance: the one its caller handed in, else one of the task's reservation, else
    /// one of `pool` (waiting while all are held).
    static func take(handedIn slot: PoolSlot?, from pool: HarnessPool) async throws(HarnessFailure) -> SlotLease {
        switch (slot, SlotReservation.current) {
        case (.some(let slot), _):
            return .pooled(slot)
        case (.none, .some(let reservation)):
            return .reserved(try reservation.lend(), from: reservation)
        case (.none, .none):
            return .pooled(await pool.acquire())
        }
    }

    /// Puts the slot back where it came from.
    func end() async {
        switch self {
        case .pooled(let slot):
            await slot.release()
        case .reserved(let slot, let reservation):
            await reservation.takeBack(slot)
        }
    }
}
