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
            InstanceVariant(suite: "reserved", listening: .reserved), using: await Self.ownSlot()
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

    /// A third caller of a two-slot pool waits until a slot is released: the pool counts it as waiting (the
    /// observable state, no pause of a guessed length) and it holds no slot until the first is released.
    @Test func poolWaitsForAReleasedSlotWhenAllAreHeld() async throws {
        // Arrange
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "2"]))
        let first = await pool.acquire()
        let second = await pool.acquire()
        let thirdHasSlot = Flag()

        // Act
        async let third: Void = {
            let slot = await pool.acquire()
            thirdHasSlot.raise()
            await slot.release()
        }()
        try await eventually("the third caller waits") { await pool.waitingCallers == 1 }
        let heldWhileWaiting = await pool.heldSlots
        let acquiredWhileFull = thirdHasSlot.isRaised
        await first.release()
        await third
        await second.release()

        // Assert
        #expect(heldWhileWaiting == 2)
        #expect(acquiredWhileFull == false)
        #expect(thirdHasSlot.isRaised)
        #expect(await pool.heldSlots == 0)
    }

    /// A body that throws is reported as the body's own error, not as a failed start, so a test can tell its own
    /// failure from the harness's; the instance is stopped and its slot, from a one-slot pool of the test's own (so the
    /// test never waits for the shared pool), is back.
    @Test func withInstanceReportsABodyFailureAsTheBodysOwnError() async {
        // Arrange
        let failure = HarnessFailure.timedOut(what: "the body")
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "1"]))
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
        await HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "1"])).acquire()
    }
}
