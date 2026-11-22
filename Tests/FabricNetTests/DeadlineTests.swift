import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// First-byte and idle deadlines by `TimeoutProfile` (ES 1.2.1, E10, C52, C82), on a scripted wire and a
/// manual clock (weaker oracle: the integration suite repeats the computed and long-poll cases through the
/// fault proxy against tuwunel).
struct DeadlineTests {
    /// A standard read with no first byte fails after 30 s as a lost read, not earlier.
    @Test func standardReadWithoutFirstByteFailsAfterThirtySeconds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.advance(by: .seconds(30) - .nanoseconds(1))
        let endingBefore = exchange.ending
        await fixture.advance(by: .nanoseconds(1))
        let failure = await read.value.failure

        // Assert
        #expect(endingBefore == .running)
        #expect(exchange.ending == .cancelled)
        #expect(failure == .connectivity(.lostAfterSend))
    }

    /// A computed `/sync` (timeout 0) waits up to its 120 s first-byte deadline, well beyond 90 s, without being cut,
    /// then completes (attack R1-P1, unit variant of `computedRequestSurvivesNinetySecondFirstByte`).
    @Test func computedRequestWaitsBeyondNinetySecondsForItsFirstByte() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let sync = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.advance(by: .seconds(120) - .nanoseconds(1))
        let endingBeforeDeadline = exchange.ending
        exchange.respond(status: 200, body: #"{"next_batch":"s1"}"#)
        let failure = await sync.value.failure

        // Assert
        #expect(endingBeforeDeadline == .running)
        #expect(failure == nil)
    }

    /// A history page (`/messages`) waits up to the computed 120 s for its first byte, well beyond 90 s, then completes: a
    /// server that fetches the history from other servers first answers late, and keeps working on it after a client
    /// gives up, so a page cut at 30 s showed a spinner, then nothing, until a third press found the answer ready (the
    /// owner's report of 2026-11-22).
    @Test func historyPageWaitsBeyondNinetySecondsForItsFirstByte() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let room = try RoomId("!history:example.org")
        let page = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetRoomEvents(roomId: room, dir: .b, limit: 250), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.advance(by: .seconds(120) - .nanoseconds(1))
        let endingBeforeDeadline = exchange.ending
        exchange.respond(status: 200, body: #"{"start":"t2","end":"t1","chunk":[]}"#)
        let failure = await page.value.failure

        // Assert
        #expect(endingBeforeDeadline == .running)
        #expect(failure == nil)
    }

    /// A long poll with a 30 s server timeout gets its first byte deadline at 45 s; the repeat after one
    /// first-byte timeout waits 30 s + 120 s.
    @Test func longPollFirstByteDeadlineIsServerTimeoutPlusFifteenSeconds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let tokens = [try SyncToken("s0"), try SyncToken("s1")]
        let poll = { @Sendable (attempt: Int) -> Task<NetworkFailure?, Never> in
            fixture.start("test.poll") {
                await outcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.send(
                        Sync(since: tokens[attempt], serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: attempt)),
                        scope: fixture.scope, options: fixture.options())
                }.failure
            }
        }

        // Act
        let first = poll(0)
        let firstExchange = await fixture.transport.next()
        await fixture.advance(by: .seconds(45) - .nanoseconds(1))
        let firstBeforeDeadline = firstExchange.ending
        await fixture.advance(by: .nanoseconds(1))
        let firstFailure = await first.value
        let repeated = poll(1)
        let repeatExchange = await fixture.transport.next()
        await fixture.advance(by: .seconds(150) - .nanoseconds(1))
        let repeatBeforeDeadline = repeatExchange.ending
        await fixture.advance(by: .nanoseconds(1))
        let repeatFailure = await repeated.value

        // Assert
        #expect(firstBeforeDeadline == .running)
        #expect(firstFailure == .connectivity(.lostAfterSend))
        #expect(repeatBeforeDeadline == .running)
        #expect(repeatFailure == .connectivity(.lostAfterSend))
    }

    /// Once bytes flow, only 60 s of silence cuts a computed response, however long it takes up to its total bound
    /// (C82; `ResponseBounds`, the time its largest answer takes at 20 KiB/s after its first-byte deadline).
    @Test func flowingComputedResponseIsCutOnlyBySixtySecondsOfSilence() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let sync = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()
        await fixture.settle()
        exchange.head()

        // Act
        for _ in 0..<6 {
            await fixture.advance(by: .seconds(50))
            exchange.bytes(20_000)
        }
        let endingAfterFiveMinutes = exchange.ending
        await fixture.advance(by: .seconds(60) - .nanoseconds(1))
        let endingBeforeSilenceDeadline = exchange.ending
        await fixture.advance(by: .nanoseconds(1))
        let failure = await sync.value.failure

        // Assert
        #expect(endingAfterFiveMinutes == .running)
        #expect(endingBeforeSilenceDeadline == .running)
        #expect(exchange.ending == .cancelled)
        #expect(failure == .connectivity(.lostAfterSend))
    }

    /// An upload whose body keeps going out is not cut by the 60 s first-byte deadline of `.transfer`.
    @Test func uploadSendingBytesIsNotCutBeforeItsAnswer() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let file = StagedFile(url: URL(filePath: "/staged/fabric-upload-test.bin"), byteCount: 10_000_000)
        let endpoint = UploadContentToMXC(serverName: try ServerName("fabric.test"), mediaId: "abc", file: file)
        let transfer = TransferID(owner: "intent-1", part: .original)
        let upload = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(endpoint), options: fixture.options()), progress: transfer)
        }
        let exchange = await fixture.transport.next()

        // Act
        for step in 1...5 {
            await fixture.advance(by: .seconds(50))
            exchange.sent(Int64(step) * 2_000_000)
        }
        let endingAfterUpload = exchange.ending
        exchange.respond(status: 200, body: "{}")
        let receipt = await upload.value

        // Assert
        #expect(endingAfterUpload == .running)
        #expect((try? receipt.get())?.uri == (try MxcUri("mxc://fabric.test/abc")))
    }
}
