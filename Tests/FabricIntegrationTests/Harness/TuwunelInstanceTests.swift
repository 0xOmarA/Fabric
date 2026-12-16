import Foundation
import Testing

import FabricCore
import FabricJSON
@testable import FabricTestHarness

/// Acceptance tests of `TuwunelInstance`: template clones, readiness, registration, the server cap.
struct TuwunelInstanceTests {
    /// An instance cloned from the variant's template (built on first use) is a working server: it answers
    /// `/versions` with the versions it speaks, registers through raw UIA, and the token works, as the server's answer
    /// to who it belongs to shows. How fast it starts is no test's oracle (owner decision 18). The slot is the test's
    /// own, as in every server test of this suite, so none waits behind the shared pool's starts.
    @Test func registeredUserAuthenticatesAsItself() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "registration"), using: await Self.ownSlot()) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")

            // Act
            let versions = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
            let whoami = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)

            // Assert
            #expect(versions.status == 200)
            #expect(try versions.document().root.member("versions").elements().isEmpty == false)
            let root = try whoami.document().root
            #expect(whoami.status == 200)
            #expect(try root.decode(String.self, at: "user_id") == alice.userID.rawValue)
            #expect(try root.decode(String.self, at: "device_id") == alice.deviceID.rawValue)
            #expect(alice.userID.server.rawValue == "fabric.test")
        }
    }

    /// The first user of a variant with an admin room is its admin and sees the admin room as joined.
    @Test func firstUserOfAdminRoomVariantJoinsTheAdminRoom() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "admin"), using: await Self.ownSlot()) { instance in
            // Arrange
            let admin = try await instance.admin()

            // Act
            let joined = try await instance.adminRequest(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms"))

            // Assert
            #expect(joined.status == 200)
            #expect(try joined.document().root.member("joined_rooms").elements().count == 1)
            #expect(try await instance.admin() == admin)
        }
    }

    /// A variant without an admin room has no admin to ask, a database that names no operator has none either, and a
    /// variant with the admin room on a template database has its operator as the admin. The guard is a pure function
    /// of the variant and the database, so no server starts.
    @Test func adminIsTheOperatorOnlyOfAVariantWithTheAdminRoomAndADatabaseNamingIt() throws {
        // Arrange
        let operatorAccount = TestAccount(
            userID: try UserId("@operator:fabric.test"), deviceID: try DeviceId("OPERATOR"), accessToken: "unused", password: "unused")

        // Act
        let withRoom = try TuwunelInstance.admin(adminRoom: .created, operatorAccount: .registered(operatorAccount))
        let withoutRoom = #expect(throws: HarnessFailure.self) {
            try TuwunelInstance.admin(adminRoom: .absent, operatorAccount: .registered(operatorAccount))
        }
        let unnamed = #expect(throws: HarnessFailure.self) { try TuwunelInstance.admin(adminRoom: .created, operatorAccount: .unknown) }

        // Assert
        #expect(withRoom == operatorAccount)
        #expect(withoutRoom == .invalidVariant(reason: "this variant has no admin room, so no user is admin"))
        #expect(unnamed == .invalidVariant(reason: "a prebuilt database names no operator account"))
    }

    /// A variant that must know its URL before it starts binds a port the harness reserved.
    @Test func reservedPortInstanceAnswersOnTheReservedPort() async throws {
        try await TuwunelInstance.withInstance(
            InstanceVariant(suite: "reserved", configuration: .init(listening: .reserved)), using: await Self.ownSlot()
        ) { instance in
            // Arrange
            let port = instance.baseURL.port

            // Act
            let versions = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)

            // Assert
            #expect(port != nil)
            #expect(versions.status == 200)
        }
    }

    /// A third caller of a two-slot pool waits until a slot is released: the pool counts it as waiting before it holds
    /// a slot, and it holds none until the first is released. The test races the pool's count of waiting callers
    /// reaching one against the third caller's `acquire()` returning, so a pool that grants a slot beyond its capacity
    /// loses the race at once instead of the test polling or pausing.
    @Test func poolWaitsForAReleasedSlotWhenAllAreHeld() async {
        // Arrange
        let pool = HarnessPool(capacity: 2, environment: .current)
        let first = await pool.acquire()
        let second = await pool.acquire()
        let thirdHasSlot = Flag()
        let thirdAcquired = AsyncStream<Void>.makeStream()

        // Act
        async let third: Void = {
            let slot = await pool.acquire()
            thirdHasSlot.raise()
            thirdAcquired.continuation.yield()
            thirdAcquired.continuation.finish()
            await slot.release()
        }()
        let winner = await PendingWaits.shared.awaiting("the third caller to wait for a slot") {
            await Self.firstOf(pool: pool, thirdAcquired: thirdAcquired.stream)
        }
        let heldWhileWaiting = await pool.heldSlots
        let acquiredWhileFull = thirdHasSlot.isRaised
        await first.release()
        await third
        await second.release()

        // Assert
        #expect(winner == .thirdWaits)
        #expect(heldWhileWaiting == 2)
        #expect(acquiredWhileFull == false)
        #expect(thirdHasSlot.isRaised)
        #expect(await pool.heldSlots == 0)
    }

    /// Which side of `firstOf(pool:thirdAcquired:)` came first.
    private enum PoolRaceWinner: Sendable, Equatable {
        /// The pool counted the third caller as waiting.
        case thirdWaits
        /// The third caller's `acquire()` returned.
        case thirdAcquired
    }

    /// Whichever comes first: `pool` counting one waiting caller, or `thirdAcquired` delivering the third caller's
    /// slot; the other side is cancelled, so the race ends either way. `nil` only when both sides end empty.
    private static func firstOf(pool: HarnessPool, thirdAcquired: AsyncStream<Void>) async -> PoolRaceWinner? {
        await withTaskGroup(of: PoolRaceWinner?.self) { group in
            group.addTask {
                switch await pool.untilWaiting(atLeast: 1) {
                case .reached: .thirdWaits
                case .cancelled: nil
                }
            }
            group.addTask {
                for await _ in thirdAcquired {
                    return .thirdAcquired
                }
                return nil
            }
            let winner = await group.next() ?? nil
            group.cancelAll()
            return winner
        }
    }

    /// A body that throws is reported as the body's own error, not as a failed start, so a test can tell its own
    /// failure from the harness's; the instance is stopped and its slot, from a one-slot pool of the test's own (so the
    /// test never waits for the shared pool), is back.
    @Test func withInstanceReportsABodyFailureAsTheBodysOwnError() async {
        // Arrange
        let failure = HarnessFailure.timedOut(what: "the body")
        let pool = HarnessPool(capacity: 1, environment: .current)
        let slot = await pool.acquire()

        // Act
        let reported = await #expect(throws: InstanceRunFailure<HarnessFailure>.self) {
            try await TuwunelInstance.withInstance(InstanceVariant(suite: "body-failure"), using: slot) {
                (_: TuwunelInstance) async throws(HarnessFailure) -> Int in
                throw failure
            }
        }
        let heldSlots = await pool.heldSlots

        // Assert
        #expect(reported == .body(failure))
        #expect(heldSlots == 0)
    }

    /// A slot of a one-slot pool of the calling test's own: the server it starts counts against no other test's pool,
    /// and no other test's start delays it. `withInstance` releases it when the instance stops.
    private static func ownSlot() async -> PoolSlot {
        await HarnessPool(capacity: 1, environment: .current).acquire()
    }
}
