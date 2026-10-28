import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Per-operation rate-limit pauses against tuwunel's real media limiter and the fault proxy's HTML 429s
/// (ES 1.3.5, BB-A16, attack R2-PERFORMANCE-13).
@Suite(.scratchDirectory)
struct RateLimitIntegrationTests {
    /// BB-A16: tuwunel's media-create limiter answers the second `createContent` with `M_LIMIT_EXCEEDED` and no
    /// delay, so creations pause for the policy's 5 s: none is sent meanwhile, while another operation of the
    /// same pool (the upload that fulfils the pending creation) and operations of other pools continue; a proxy HTML 429 with `Retry-After: 20` on profile reads holds profile reads (and
    /// only them) for 20 s; after the pauses nothing is sent for 10 idle minutes (weaker scope: no sync engine
    /// runs here, so the idle check shows that pauses leave no retry loop behind; the long-poll part is DC's
    /// and W13.1's).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func rateLimitPausesOperationAndHonoursRetryAfter() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-ratelimit", media: .createRateLimited)) { fixture in
            // Arrange
            let created = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
            }
            let limited = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
            }
            let staged = try Self.stagedFile(bytes: 2_048)
            let mediaUri = try created.get().value.contentUri
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/profile/"),
                .replace(ReplacementResponse(status: 429, body: .text("<html>Too Many Requests</html>"), contentType: "text/html", headers: ["Retry-After": "20"]), forward: .never),
                times: 1)
            let profileLimited = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetUserProfile(userId: fixture.alice.userID), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }

            // Act
            async let pausedCreate = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
            }
            async let pausedProfile = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetUserProfile(userId: fixture.alice.userID), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            let upload = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.upload(
                    UploadRequest(scope: fixture.scope, operation: .toCreated(UploadContentToMXC(serverName: mediaUri.server, mediaId: mediaUri.mediaId, file: staged)), options: fixture.options()),
                    progress: TransferID(owner: "bb-a16", part: .original))
            }
            let capabilities = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            try await Task.sleep(for: .milliseconds(1_500))
            let duringPause = try await fixture.proxy.counters().requests
            try await fixture.advance(by: .seconds(5), step: .milliseconds(100))
            let createAfterPause = await pausedCreate
            try await fixture.advance(by: .seconds(15), step: .milliseconds(500))
            let profileAfterPause = await pausedProfile
            let beforeIdle = try await fixture.proxy.log().count
            try await fixture.advance(by: .seconds(600), step: .seconds(5))
            try await Task.sleep(for: .milliseconds(300))
            let afterIdle = try await fixture.proxy.log().count

            // Assert
            #expect(created.networkFailure == nil)
            #expect(limited.networkFailure == .rateLimited(retryAfter: nil))
            #expect(profileLimited.networkFailure == .rateLimited(retryAfter: .seconds(20)))
            #expect(upload.networkFailure == nil)
            #expect(capabilities.networkFailure == nil)
            #expect(Self.count(duringPause, "POST /_matrix/media/v1/create") == 2)
            #expect(Self.count(duringPause, "GET /_matrix/client/v3/profile/") == 1)
            #expect(createAfterPause.networkFailure == nil)
            #expect(profileAfterPause.networkFailure == nil)
            #expect(afterIdle == beforeIdle)
        }
    }

    /// "Join all rooms of this space" answered with 429 and `Retry-After: 30` on `joinRoom` holds only joins:
    /// a message and a receipt in another room go out while the coordinator's test clock has not moved at all (the
    /// pause can only end when the test advances that clock, so a send held by it would never finish), and the join
    /// waits its 30 s. The clock, not a wall-clock second, is the oracle: the fault-matrix sweep found the one-second
    /// bound failing on a loaded machine (1.16 s) with nothing held.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func joinRateLimitDoesNotDelayMessageSends() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-join")) { fixture in
            // Arrange
            let joinTarget = try await fixture.createRoom(name: "Space child")
            let chat = try await fixture.createRoom(name: "Chat")
            let lastEvent = try EventId(try await fixture.sendText("before", to: chat))
            let messageType = try EventType("m.room.message")
            try await fixture.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/rooms/[^/]+/join$"),
                .replace(ReplacementResponse(status: 429, body: .json(["errcode": "M_LIMIT_EXCEEDED"]), headers: ["Retry-After": "30"]), forward: .never),
                times: 1)
            let firstJoin = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(JoinRoomById(roomId: joinTarget), scope: fixture.scope, options: fixture.options())
            }

            // Act
            async let secondJoin = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(JoinRoomById(roomId: joinTarget), scope: fixture.scope, options: fixture.options())
            }
            let pausedAt = fixture.clocks.continuous.now
            async let message = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    SendMessage(roomId: chat, eventType: messageType, txnId: TransactionId.generate(), content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "during the join pause")])),
                    scope: fixture.scope, options: fixture.options())
            }
            async let receipt = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(PostReceipt(roomId: chat, receiptType: .mRead, eventId: lastEvent), scope: fixture.scope, options: fixture.options())
            }
            let sends = [await message.networkFailure, await receipt.networkFailure]
            let clockAfterSends = fixture.clocks.continuous.now
            let joinsDuringPause = Self.count(try await fixture.proxy.counters().requests, "POST /_matrix/client/v3/rooms/", suffix: "/join")
            try await fixture.advance(by: .seconds(29), step: .seconds(1))
            try await Task.sleep(for: .milliseconds(200))
            let joinsBeforeDelay = Self.count(try await fixture.proxy.counters().requests, "POST /_matrix/client/v3/rooms/", suffix: "/join")
            try await fixture.advance(by: .seconds(1), step: .milliseconds(100))
            let joined = await secondJoin

            // Assert
            #expect(firstJoin.networkFailure == .rateLimited(retryAfter: .seconds(30)))
            #expect(sends == [nil, nil])
            #expect(clockAfterSends == pausedAt)
            #expect(joinsDuringPause == 1)
            #expect(joinsBeforeDelay == 1)
            #expect(joined.networkFailure == nil)
        }
    }

    /// The requests whose `METHOD path` key starts with `prefix` and ends with `suffix`.
    static func count(_ requests: [String: Int], _ prefix: String, suffix: String = "") -> Int {
        requests.filter { $0.key.hasPrefix(prefix) && $0.key.hasSuffix(suffix) }.values.reduce(0, +)
    }

    /// A file of `bytes` bytes in the test's scratch scope, staged for an upload.
    static func stagedFile(bytes: Int) throws -> StagedFile {
        let url = try TestScratch.newFolder(named: "staged").appending(path: "upload.bin", directoryHint: .notDirectory)
        try Data(repeating: 0x5A, count: bytes).write(to: url)
        return StagedFile(url: url, byteCount: UInt64(bytes))
    }
}
