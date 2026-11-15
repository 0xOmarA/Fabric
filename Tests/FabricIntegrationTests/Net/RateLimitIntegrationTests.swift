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
    /// and W13.1's). The paused calls are tracked roots of the coordinator's activity, so `idle()` returns once each
    /// was answered or parked on its pause, and each pause is found by its root's label at its exact deadline. The
    /// creation the pause held is answered by the proxy: tuwunel's bucket refills on its own real clock, which the test
    /// does not move, so whether tuwunel would grant it after five test seconds is not the subject.
    ///
    /// The bucket holds one creation and gains one a real second, so two creations sent one after the other met it
    /// full again whenever more than a second passed between them, as on a loaded Mac in a whole run (2026-11-15: the
    /// second granted, no pause, three creations sent). So the two creations are sent together and the proxy holds
    /// both before forwarding (its virtual clock); one advance forwards them in the same instant, and tuwunel grants
    /// one and refuses the other, whichever reaches it first.
    @Test
    func rateLimitPausesOperationAndHonoursRetryAfter() async throws {
        try await NetFixture.with(configuration: ServerConfiguration(media: .createRateLimited), proxyClock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(ProxyMatch(method: .post, path: "^/_matrix/media/v1/create$"), .delay(.seconds(1), at: .request), times: 2)
            let creations = (0..<2).map { number in
                fixture.clocks.activity.root("test.create\(number)") {
                    await netOutcome { () throws(NetworkFailure) in
                        try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
                    }
                }
            }
            try await fixture.proxy.awaitParked(.exactly(2))
            try await fixture.proxy.advanceClock(by: .seconds(1))
            let outcomes = [await creations[0].value, await creations[1].value]
            let granted = outcomes.filter { $0.networkFailure == nil }
            let refused = outcomes.compactMap(\.networkFailure)
            guard let created = granted.first else {
                Issue.record("tuwunel granted neither of two creations sent together: \(refused)")
                return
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
            let pausedCreate = fixture.clocks.activity.root("test.pausedCreate") {
                await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
                }
            }
            let pausedProfile = fixture.clocks.activity.root("test.pausedProfile") {
                await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.read(GetUserProfile(userId: fixture.alice.userID), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
                }
            }
            let upload = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.upload(
                    UploadRequest(scope: fixture.scope, operation: .toCreated(UploadContentToMXC(serverName: mediaUri.server, mediaId: mediaUri.mediaId, file: staged)), options: fixture.options()),
                    progress: TransferID(owner: "bb-a16", part: .original))
            }
            let capabilities = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            let parked = await Self.idle(fixture, "the paused create and profile read to park on their pauses")
            let pausesWhileParked = fixture.clocks.sleepers
            let duringPause = try await fixture.proxy.counters().requests
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/media/v1/create$"),
                .replace(ReplacementResponse(status: 200, body: .json(["content_uri": mediaUri.jsonValue()])), forward: .never), times: 1)
            await fixture.advance(by: .seconds(5), step: .milliseconds(100))
            let createAfterPause = await pausedCreate.value
            let afterCreatePause = try await fixture.proxy.counters().requests
            await fixture.advance(by: .seconds(15), step: .milliseconds(500))
            let profileAfterPause = await pausedProfile.value
            let idleMark = try await fixture.proxy.logMark()
            await fixture.advance(by: .seconds(600), step: .seconds(5))
            let idleAfterPauses = await Self.idle(fixture, "the coordinator to settle after ten idle minutes")
            let sentWhileIdle = try await fixture.proxy.log(since: idleMark)

            // Assert
            #expect(granted.count == 1)
            #expect(refused == [.rateLimited(retryAfter: nil)])
            #expect(profileLimited.networkFailure == .rateLimited(retryAfter: .seconds(20)))
            #expect(upload.networkFailure == nil)
            #expect(capabilities.networkFailure == nil)
            #expect(parked == .reached)
            #expect(Self.deadlines(of: "test.pausedCreate", in: pausesWhileParked) == [.seconds(5)])
            #expect(Self.deadlines(of: "test.pausedProfile", in: pausesWhileParked) == [.seconds(20)])
            #expect(Self.count(duringPause, "POST /_matrix/media/v1/create") == 2)
            #expect(Self.count(duringPause, "GET /_matrix/client/v3/profile/") == 1)
            #expect(Self.count(afterCreatePause, "POST /_matrix/media/v1/create") == 3)
            #expect(createAfterPause.networkFailure == nil)
            #expect(profileAfterPause.networkFailure == nil)
            #expect(idleAfterPauses == .reached)
            #expect(sentWhileIdle.isEmpty)
        }
    }

    /// "Join all rooms of this space" answered with 429 and `Retry-After: 30` on `joinRoom` holds only joins:
    /// a message and a receipt in another room go out while the coordinator's test clock has not moved at all (the
    /// pause can only end when the test advances that clock, so a send held by it would never finish), and the join
    /// waits its 30 s. The clock, not a wall-clock second, is the oracle: the fault-matrix sweep found the one-second
    /// bound failing on a loaded machine (1.16 s) with nothing held. The calls are tracked roots of the coordinator's
    /// activity: after 29 s and `idle()`, the second join is still parked on its pause, found by its root's label at
    /// exactly 30 s past the first join's answer.
    @Test
    func joinRateLimitDoesNotDelayMessageSends() async throws {
        try await NetFixture.with { fixture in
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
            let secondJoin = fixture.clocks.activity.root("test.secondJoin") {
                await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.send(JoinRoomById(roomId: joinTarget), scope: fixture.scope, options: fixture.options())
                }
            }
            let pausedAt = fixture.clocks.continuous.now
            let message = fixture.clocks.activity.root("test.message") {
                await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.send(
                        SendMessage(roomId: chat, eventType: messageType, txnId: TransactionId.generate(), content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "during the join pause")])),
                        scope: fixture.scope, options: fixture.options())
                }
            }
            let receipt = fixture.clocks.activity.root("test.receipt") {
                await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.send(PostReceipt(roomId: chat, receiptType: .mRead, eventId: lastEvent), scope: fixture.scope, options: fixture.options())
                }
            }
            let sends = [await message.value.networkFailure, await receipt.value.networkFailure]
            let clockAfterSends = fixture.clocks.continuous.now
            let joinsDuringPause = Self.count(try await fixture.proxy.counters().requests, "POST /_matrix/client/v3/rooms/", suffix: "/join")
            await fixture.advance(by: .seconds(29), step: .seconds(1))
            let parked = await Self.idle(fixture, "the second join to park on its pause after 29 s")
            let pauseAfter29Seconds = Self.deadlines(of: "test.secondJoin", in: fixture.clocks.sleepers)
            let joinsBeforeDelay = Self.count(try await fixture.proxy.counters().requests, "POST /_matrix/client/v3/rooms/", suffix: "/join")
            await fixture.advance(by: .seconds(1), step: .milliseconds(100))
            let joined = await secondJoin.value

            // Assert
            #expect(firstJoin.networkFailure == .rateLimited(retryAfter: .seconds(30)))
            #expect(sends == [nil, nil])
            #expect(clockAfterSends == pausedAt)
            #expect(joinsDuringPause == 1)
            #expect(parked == .reached)
            #expect(pauseAfter29Seconds == [pausedAt.offset + .seconds(30)])
            #expect(joinsBeforeDelay == 1)
            #expect(joined.networkFailure == nil)
        }
    }

    /// Waits, under a pending wait named `what`, until the coordinator's activity is idle: no tracked task busy and none
    /// waiting on an exchange, so every tracked call has been answered or is parked on a sleeper.
    static func idle(_ fixture: NetFixture, _ what: String) async -> ActivityWaitEnd {
        await PendingWaits.shared.awaiting(what) {
            await fixture.clocks.activity.idle()
        }
    }

    /// The deadlines of the sleepers of the tracked root `root` and its children (an admission wait sleeps in the
    /// child `<root>.deadline`), in the order an advance wakes them.
    static func deadlines(of root: String, in sleepers: [SleeperInfo]) -> [Duration] {
        sleepers.filter { sleeper in sleeper.label.map { $0 == root || $0.hasPrefix("\(root).") } ?? false }.map(\.deadline)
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
