import Foundation
import Testing

import FabricTestHarness
import Synchronization

/// Tests of requests for several pool slots and of `SlotReservation`: slots taken together, never held in part
/// while waiting, returned when the test ends, and lent to the servers a test starts under the
/// `reservedServerSlots` trait.
struct SlotReservationTests {
    /// A reservation of two waits while only one slot is free and holds none meanwhile: a single caller that
    /// arrives later takes the free slot, and the reservation gets both slots once two are free together.
    @Test func reservationWaitsUntilAllItsSlotsAreFreeWhileSingleCallersTakeFreeOnes() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "3"]))
        let first = await pool.acquire()
        let second = await pool.acquire()

        // Act
        async let reservation = pool.reserve(2)
        try await eventually("the reservation waits") { await pool.waitingCallers == 1 }
        let later = await pool.acquire()
        await first.release()
        let waitingAfterOneRelease = await pool.waitingCallers
        await later.release()
        let held = try await reservation
        let heldWithReservation = await pool.heldSlots
        await held.run {}
        await second.release()

        // Assert
        #expect(waitingAfterOneRelease == 1)
        #expect(held.size == 2)
        #expect(heldWithReservation == 3)
        #expect(await pool.heldSlots == 0)
        #expect(await pool.waitingCallers == 0)
    }

    /// A caller that holds a slot and asks for a second one gets the free slot while `acquireAll` waits for every
    /// slot, instead of queueing behind it while it waits for the caller's own slot; `acquireAll` completes once
    /// both are released.
    @Test(.timeLimit(.minutes(1))) func callerHoldingASlotGetsASecondWhileAcquireAllWaits() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "2"]))
        let held = await pool.acquire()
        async let all = pool.acquireAll()
        try await eventually("acquireAll waits") { await pool.waitingCallers == 1 }

        // Act
        let second = await pool.acquire()
        let heldByCaller = await pool.heldSlots
        await second.release()
        await held.release()
        let slots = await all
        let heldByAcquireAll = await pool.heldSlots
        for slot in slots {
            await slot.release()
        }

        // Assert
        #expect(heldByCaller == 2)
        #expect(slots.count == 2)
        #expect(heldByAcquireAll == 2)
        #expect(await pool.heldSlots == 0)
    }

    /// `withEverySlot` holds every slot while its body runs and returns them all when the body returns.
    @Test func everySlotIsHeldDuringTheBodyAndReturnedAfterIt() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "3"]))

        // Act
        let heldDuringBody = await pool.withEverySlot { _ async -> Int in await pool.heldSlots }

        // Assert
        #expect(heldDuringBody == 3)
        #expect(await pool.heldSlots == 0)
    }

    /// A timing body that throws (its server did not start, a request failed) still returns every slot, so the
    /// tests after it are not left waiting for slots that nobody will release.
    @Test func everySlotIsReturnedWhenTheBodyThrows() async {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "3"]))
        let thrown = HarnessFailure.timedOut(what: "the timed start")

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            try await pool.withEverySlot { _ throws(HarnessFailure) -> Int in throw thrown }
        }

        // Assert
        #expect(failure == thrown)
        #expect(await pool.heldSlots == 0)
        #expect(await pool.waitingCallers == 0)
    }

    /// An instance started on the slot `withEverySlot` lends is stopped when the body using it throws, and its
    /// slot goes back with the others: the server is gone and the pool is free.
    @Test func instanceOnTheLentSlotStopsAndItsSlotReturnsWhenTheBodyThrows() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "1"]))
        let started = ProcessBox()
        let thrown = HarnessFailure.timedOut(what: "the request after the start")

        // Act
        let failure = await #expect(throws: InstanceRunFailure<HarnessFailure>.self) {
            try await pool.withEverySlot { slot throws(InstanceRunFailure<HarnessFailure>) -> Int in
                try await TuwunelInstance.withInstance(InstanceVariant(suite: "every-slot"), using: slot) {
                    instance throws(HarnessFailure) -> Int in
                    started.keep(instance.process)
                    throw thrown
                }
            }
        }

        // Assert
        let process = try #require(started.process)
        #expect(failure == .body(thrown))
        #expect(process.exit != nil)
        #expect(await pool.heldSlots == 0)
    }

    /// A reservation the pool could never grant (more slots than it has) is refused at once instead of waiting
    /// forever.
    @Test func reservationLargerThanThePoolIsRefusedAtOnce() async {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "2"]))

        // Act
        let failure = await #expect(throws: HarnessFailure.self) { try await pool.reserve(3) }

        // Assert
        #expect(failure == .reservationRefused(requested: 3, poolSize: 2))
        #expect(await pool.heldSlots == 0)
    }

    /// While `run` runs the reservation is the task's current one and its slots count as held; when it ends the
    /// slots are back in the pool and the task has no reservation.
    @Test func reservationIsCurrentDuringItsRunAndReturnsItsSlotsAfterwards() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "2"]))
        let reservation = try await pool.reserve(2)

        // Act
        let during = await reservation.run { () async -> ReservationView in
            ReservationView(currentSize: SlotReservation.current?.size, heldSlots: await pool.heldSlots)
        }
        let after = ReservationView(currentSize: SlotReservation.current?.size, heldSlots: await pool.heldSlots)

        // Assert
        #expect(during == ReservationView(currentSize: 2, heldSlots: 2))
        #expect(after == ReservationView(currentSize: nil, heldSlots: 0))
    }

    /// Under the trait, the test function runs with its reservation as the current one; a server started while
    /// the reserved one runs is refused, and once that one stops its slot serves the test's next server.
    @Test(.reservedServerSlots(1)) func serverBeyondTheReservationIsRefusedAndAStoppedServersSlotIsReused() async throws {
        // Arrange
        let variant = InstanceVariant(suite: "reservation")
        let first = try await TuwunelInstance.start(variant)

        // Act
        let beyond = await #expect(throws: HarnessFailure.self) { try await TuwunelInstance.start(variant) }
        await first.stop()
        let next = try await TuwunelInstance.start(variant)
        let versions = try await next.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
        await next.stop()

        // Assert
        #expect(SlotReservation.current?.size == 1)
        #expect(beyond == .reservationExhausted(reserved: 1))
        #expect(versions.status == 200)
    }
}

/// What a test saw of the task's reservation and its pool at one moment.
private struct ReservationView: Sendable, Equatable {
    /// The size of the task's current reservation, `nil` when it has none.
    let currentSize: Int?
    /// The pool's held slots.
    let heldSlots: Int
}

/// The server process a test body saw, kept for the assertions after the body ended.
private final class ProcessBox: Sendable {
    /// The process, once the body ran.
    private let kept = Mutex<ManagedProcess?>(nil)

    /// Keeps `process`.
    func keep(_ process: ManagedProcess) {
        kept.withLock { $0 = process }
    }

    /// The kept process, `nil` when the body never ran.
    var process: ManagedProcess? {
        kept.withLock { $0 }
    }
}
