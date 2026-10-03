import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// Acceptance tests of `TuwunelInstance`: template clones, readiness, registration, the server cap.
struct TuwunelInstanceTests {
    /// Builds the run's template first, then holds every pool slot so no other test starts a server, and times
    /// the start of one instance from that template (clone, launch, listening line, `/versions`).
    @Test func tuwunelStartsFromTemplateUnderOneSecond() async throws {
        // Arrange
        let variant = InstanceVariant(suite: "template-timing")
        try await TuwunelInstance.prepareTemplate(for: variant)
        let slots = await HarnessPool.shared.acquireAll()
        let clock = ContinuousClock()

        // Act
        let begin = clock.now
        let instance = try await TuwunelInstance.start(variant, using: slots[0])
        let elapsed = clock.now - begin
        let versions = try await instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
        await instance.stop()
        for slot in slots.dropFirst() {
            await slot.release()
        }

        // Assert
        #expect(elapsed < .seconds(1), "started in \(elapsed)")
        #expect(versions.status == 200)
        #expect(try versions.document().root.member("versions").elements().isEmpty == false)
    }

    /// Registers through raw UIA and proves the token works by asking the server who it belongs to.
    @Test func registeredUserAuthenticatesAsItself() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "registration")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")

            // Act
            let whoami = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)

            // Assert
            let root = try whoami.document().root
            #expect(whoami.status == 200)
            #expect(try root.decode(String.self, at: "user_id") == alice.userID.rawValue)
            #expect(try root.decode(String.self, at: "device_id") == alice.deviceID.rawValue)
            #expect(alice.userID.server.rawValue == "fabric.test")
        }
    }

    /// The first user of a variant with an admin room is its admin and sees the admin room as joined.
    @Test func firstUserOfAdminRoomVariantJoinsTheAdminRoom() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "admin")) { instance in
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

    /// A variant without an admin room has no admin to ask.
    @Test func adminRequestFailsWhenVariantHasNoAdminRoom() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "no-admin", adminRoom: .absent)) { instance in
            // Arrange
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await instance.adminRequest(request)
            }

            // Assert
            #expect(failure == .invalidVariant(reason: "this variant has no admin room, so no user is admin"))
        }
    }

    /// A variant that must know its URL before it starts binds a port the harness reserved.
    @Test func reservedPortInstanceAnswersOnTheReservedPort() async throws {
        try await TuwunelInstance.withInstance(
            InstanceVariant(suite: "reserved", listening: .reserved)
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

    /// A third caller of a two-slot pool waits until a slot is released.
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
        try await Task.sleep(for: .milliseconds(200))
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
    /// failure from the harness's.
    @Test func withInstanceReportsABodyFailureAsTheBodysOwnError() async {
        // Arrange
        let failure = HarnessFailure.timedOut(what: "the body")

        // Act
        let reported = await #expect(throws: InstanceRunFailure<HarnessFailure>.self) {
            try await TuwunelInstance.withInstance(InstanceVariant(suite: "body-failure")) {
                (_: TuwunelInstance) async throws(HarnessFailure) -> Int in
                throw failure
            }
        }

        // Assert
        #expect(reported == .body(failure))
    }
}
