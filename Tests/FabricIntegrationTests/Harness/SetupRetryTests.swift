import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

import FabricCore
import FabricJSON
@testable import FabricTestHarness

/// The harness's set-up calls at a test server are tried again when a request never got an answer (`SetupRetry`): the
/// fault proxy forwards a request and closes the connection without an answer (`dropAfterForward`), as the shared test
/// server's lost connections did on 2026-11-16 (`NSURLErrorDomain -1005`). A repeatable request is sent again after a
/// pause and answered; a `POST` that is not repeatable fails at once; a request that never gets an answer fails after
/// three tries with `testServerDidNotAnswer`; and a registration whose first connection is dropped registers under the
/// next free number. The pauses are recorded, not waited.
@Suite(.scratchDirectory)
struct SetupRetryTests {
    /// A send whose first connection is dropped is sent again after the first pause and answered; the server saw it
    /// twice, the same transaction ID both times.
    @Test func aDroppedSendIsSentAgainAfterAPauseAndAnswered() async throws {
        let path = "/_matrix/client/v3/rooms/!r:fabric.test/send/m.room.message/txn-1"
        try await ProxyFixture.with(routes: [CannedRoute(method: .put, path: path, response: .json(["event_id": "$e"]))]) { fixture in
            // Arrange
            let (retry, pauses) = Self.recordingRetry()
            try await fixture.proxy.addRule(.exactPath(path, method: .put), .dropAfterForward, times: 1)

            // Act
            let answer = try await retry.send(RawAdminRequest(method: .put, path: path, body: ["body": "hi"]), bearer: "t", through: fixture.viaProxy)

            // Assert
            #expect(answer.status == 200)
            #expect(fixture.upstreamRequests(for: path).count == 2)
            #expect(pauses.recorded == [.milliseconds(200)])
        }
    }

    /// A `POST` the server may have done before its answer was lost (`createRoom`) is not sent again: the transport
    /// failure comes back at once.
    @Test func aDroppedCreateRoomIsNotSentAgain() async throws {
        let path = "/_matrix/client/v3/createRoom"
        try await ProxyFixture.with(routes: [CannedRoute(method: .post, path: path, response: .json(["room_id": "!r:fabric.test"]))]) { fixture in
            // Arrange
            let (retry, pauses) = Self.recordingRetry()
            try await fixture.proxy.addRule(.exactPath(path, method: .post), .dropAfterForward, times: 1)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await retry.send(RawAdminRequest(method: .post, path: path, body: [:]), bearer: "t", through: fixture.viaProxy)
            }

            // Assert
            guard case .transport = failure else {
                Issue.record("a dropped createRoom failed with \(String(describing: failure)), not its transport failure")
                return
            }
            #expect(fixture.upstreamRequests(for: path).count == 1)
            #expect(pauses.recorded.isEmpty)
        }
    }

    /// A request that never gets an answer fails after three tries, two growing pauses between them, saying the test
    /// server did not answer and naming the request. The system's client sends a dropped `GET` again by itself within
    /// each try (nine requests reached the server for three tries on 2026-11-16), never a `POST`, which is why
    /// registrations were the set-up calls that failed.
    @Test func aRequestThatIsNeverAnsweredSaysTheTestServerDidNotAnswer() async throws {
        let path = "/_matrix/client/v3/account/whoami"
        try await ProxyFixture.with(routes: [CannedRoute(method: .get, path: path, response: .json(["user_id": "@a:fabric.test"]))]) { fixture in
            // Arrange
            let (retry, pauses) = Self.recordingRetry()
            try await fixture.proxy.addRule(.exactPath(path, method: .get), .dropAfterForward)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await retry.send(RawAdminRequest(method: .get, path: path), bearer: "t", through: fixture.viaProxy)
            }

            // Assert
            guard case .testServerDidNotAnswer(let request, let attempts, _) = failure else {
                Issue.record("a request never answered failed with \(String(describing: failure))")
                return
            }
            #expect(request == "GET \(path)" && attempts == 3)
            #expect(fixture.upstreamRequests(for: path).count >= 3)
            #expect(pauses.recorded == [.milliseconds(200), .milliseconds(600)])
        }
    }

    /// A registration whose first connection to tuwunel is dropped is begun again and registers the tenant's user under
    /// the next free number, a working account.
    @Test func aRegistrationWhoseFirstConnectionIsDroppedRegistersUnderTheNextNumber() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "setup-retry"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            let proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: .virtual)
            do {
                // Arrange
                let (retry, pauses) = Self.recordingRetry()
                let tenant = instance.tenant(test: "SetupRetryTests/registration", at: proxy.url, retry: retry)
                try await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .dropAfterForward, times: 1)

                // Act
                let alice = try await tenant.registerUser(prefix: "alice")
                let whoami = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)

                // Assert
                #expect(alice.userID.rawValue.hasPrefix("@" + tenant.naming.localpart(prefix: "alice", number: 1 + SetupRetry.retryNumberStep) + ":"))
                #expect(whoami.status == 200)
                #expect(await tenant.users.map(\.userID) == [alice.userID])
                #expect(pauses.recorded == [.milliseconds(200)])
            } catch {
                await proxy.stop()
                throw error
            }
            await proxy.stop()
        }
    }

    /// A retry that records its pauses instead of waiting them.
    private static func recordingRetry() -> (SetupRetry, PauseRecord) {
        let pauses = PauseRecord()
        return (SetupRetry { duration in pauses.add(duration) }, pauses)
    }
}

/// The pauses a retry asked for, in order.
private final class PauseRecord: Sendable {
    /// The pauses so far.
    private let pauses = Mutex<[Duration]>([])

    /// Records `pause`.
    func add(_ pause: Duration) {
        pauses.withLock { $0.append(pause) }
    }

    /// The pauses so far, in order.
    var recorded: [Duration] {
        pauses.withLock { $0 }
    }
}
