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
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.clock.advance(by: .seconds(29), step: .seconds(1))
        let endingBefore = exchange.ending
        await fixture.clock.advance(by: .seconds(1), step: .milliseconds(500))
        let failure = await read.failure

        // Assert
        #expect(endingBefore == .running)
        #expect(exchange.ending == .cancelled)
        #expect(failure == .connectivity(.lostAfterSend))
    }

    /// A computed `/sync` (timeout 0) waits 90 s for its first byte without being cut (deadline 120 s), then
    /// completes (attack R1-P1, unit variant of `computedRequestSurvivesNinetySecondFirstByte`).
    @Test func computedRequestWaitsBeyondNinetySecondsForItsFirstByte() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        async let sync = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.clock.advance(by: .seconds(90), step: .seconds(5))
        let endingAtNinety = exchange.ending
        exchange.respond(status: 200, body: #"{"next_batch":"s1"}"#)
        let failure = await sync.failure

        // Assert
        #expect(endingAtNinety == .running)
        #expect(failure == nil)
    }

    /// A long poll with a 30 s server timeout gets its first byte deadline at 45 s; the repeat after one
    /// first-byte timeout waits 30 s + 120 s.
    @Test func longPollFirstByteDeadlineIsServerTimeoutPlusFifteenSeconds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let tokens = [try SyncToken("s0"), try SyncToken("s1")]
        let poll = { @Sendable (attempt: Int) async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: tokens[attempt], serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: attempt)),
                    scope: fixture.scope, options: fixture.options())
            }.failure
        }

        // Act
        async let first = poll(0)
        let firstExchange = await fixture.transport.next()
        await fixture.clock.advance(by: .seconds(44), step: .seconds(1))
        let firstAt44 = firstExchange.ending
        await fixture.clock.advance(by: .seconds(1), step: .milliseconds(500))
        let firstFailure = await first
        async let repeated = poll(1)
        let repeatExchange = await fixture.transport.next()
        await fixture.clock.advance(by: .seconds(149), step: .seconds(1))
        let repeatAt149 = repeatExchange.ending
        await fixture.clock.advance(by: .seconds(1), step: .milliseconds(500))
        let repeatFailure = await repeated

        // Assert
        #expect(firstAt44 == .running)
        #expect(firstFailure == .connectivity(.lostAfterSend))
        #expect(repeatAt149 == .running)
        #expect(repeatFailure == .connectivity(.lostAfterSend))
    }

    /// Once bytes flow, only 60 s of silence cuts a computed response, however long it takes in total (C82).
    @Test func flowingComputedResponseIsCutOnlyBySixtySecondsOfSilence() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        async let sync = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        for _ in 0..<6 {
            await fixture.clock.advance(by: .seconds(50), step: .seconds(5))
            exchange.bytes(20_000)
        }
        let endingAfterFiveMinutes = exchange.ending
        await fixture.clock.advance(by: .seconds(61), step: .seconds(1))
        let failure = await sync.failure

        // Assert
        #expect(endingAfterFiveMinutes == .running)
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
        async let upload = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(endpoint), options: fixture.options()), progress: transfer)
        }
        let exchange = await fixture.transport.next()

        // Act
        for step in 1...5 {
            await fixture.clock.advance(by: .seconds(50), step: .seconds(5))
            exchange.sent(Int64(step) * 2_000_000)
        }
        let endingAfterUpload = exchange.ending
        exchange.respond(status: 200, body: "{}")
        let receipt = await upload

        // Assert
        #expect(endingAfterUpload == .running)
        #expect((try? receipt.get())?.uri == (try MxcUri("mxc://fabric.test/abc")))
    }
}
