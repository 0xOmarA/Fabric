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
/// pause and answered; a `POST` that is not repeatable fails at once; a registration whose first connection is dropped registers under the
/// next free number. The pauses are recorded, not waited.
@Suite(.scratchDirectory)
struct SetupRetryTests {
    /// Lose the answer after the server handles the write. Repeat the same transaction for a send,
    /// but never submit a second room creation after losing its first response.
    @Test func lostResponsesRespectIdempotence() async throws {
        try await withTenantProxy { tenant, proxy in
            let alice = try await tenant.registerUser(prefix: "alice")
            let create = RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: [:])
            let room = try await tenant.request(create, as: alice).document().root.decode(String.self, at: "room_id")
            let path = "/_matrix/client/v3/rooms/\(room)/send/m.room.message/txn-1"
            let send = RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": "hello"])
            let client = HarnessHTTP(baseURL: proxy.url)
            let (retry, pauses) = Self.recordingRetry()
            try await proxy.addRule(.exactPath(path, method: .put), .dropAfterForward, times: 1)
            let answer = try await retry.send(send, bearer: alice.accessToken, through: client)
            #expect(answer.status == 200)
            #expect(pauses.recorded == [.milliseconds(200)])

            try await proxy.addRule(.exactPath(create.path, method: .post), .dropAfterForward, times: 1)
            let failure = await #expect(throws: HarnessFailure.self) {
                try await retry.send(create, bearer: alice.accessToken, through: client)
            }
            guard case .transport = failure else {
                Issue.record("Expected the lost response to be reported to the caller")
                return
            }
            let requests = try await proxy.counters().requests
            #expect(requests["PUT \(path)"] == 2)
            #expect(requests["POST \(create.path)"] == 1)
            #expect(pauses.recorded == [.milliseconds(200)])
        }
    }

    @Test func aRegistrationWhoseFirstConnectionIsDroppedRegistersUnderTheNextNumber() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "setup-retry"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            let proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: .virtual)
            do {
                let (retry, pauses) = Self.recordingRetry()
                let tenant = instance.tenant(test: "SetupRetryTests/registration", at: proxy.url, retry: retry)
                try await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .dropAfterForward, times: 1)

                let alice = try await tenant.registerUser(prefix: "alice")
                let whoami = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)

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

    func add(_ pause: Duration) {
        pauses.withLock { $0.append(pause) }
    }

    /// The pauses so far, in order.
    var recorded: [Duration] {
        pauses.withLock { $0 }
    }
}
