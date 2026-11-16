import FabricAPI
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricNet

/// No answer may grow or last without a bound (hostile-input audit A11, `ResponseBounds`): a body just at its bound is
/// still read, one byte more cancels the exchange as too large; an answer still trickling at its total bound fails as a
/// timeout, though no idle deadline passed. On a scripted wire and a manual clock; the in-memory server's endless and
/// paced answers are in `ResponseBoundsServerTests`. Each test fails its exchange after the act, which does nothing
/// to an exchange the bound already ended and ends one it did not, so a missing bound fails the test instead of hanging
/// it.
@Suite(.scratchDirectory)
struct ResponseBoundsTests {
    /// Every row of the table, as `ResponseBounds` documents it: each total is the kind's first-byte deadline plus its
    /// largest answer, and an upload's body, at the 20 KiB/s of the slowest link (C82).
    @Test func eachKindOfRequestHasItsBound() {
        // Arrange
        let mebibyte = 1 << 20
        let longPoll = TimeoutProfile.longPoll(serverTimeout: .seconds(30), attempt: 0)
        let plan = FileBodyPlan(url: URL(filePath: "/dev/null"), start: .wholeBody, head: ResponseHeadRecord())

        // Act
        let bounds = [
            ResponseBounds.bound(profile: longPoll, destination: .spillSync, download: nil),
            ResponseBounds.bound(profile: .computed(attempt: 0), destination: .memory, download: nil),
            ResponseBounds.bound(profile: .standard, destination: .memory, download: nil),
            ResponseBounds.bound(profile: .discovery, destination: .memory, download: nil),
            ResponseBounds.bound(profile: .tokenRotation, destination: .memory, download: nil),
            ResponseBounds.bound(profile: .transfer, destination: .memory, download: nil, effect: .nonIdempotentWrite),
            ResponseBounds.bound(profile: .transfer, destination: .file(plan), download: .advertised(bytes: 50 * Int64(mebibyte))),
            ResponseBounds.bound(profile: .transfer, destination: .file(plan), download: .unadvertised),
        ]

        // Assert
        #expect(bounds == [
            ResponseBound(bytes: 256 * mebibyte, total: .seconds(45 + 13_108)),
            ResponseBound(bytes: 256 * mebibyte, total: .seconds(120 + 13_108)),
            ResponseBound(bytes: 64 * mebibyte, total: .seconds(30 + 3_277)),
            ResponseBound(bytes: mebibyte, total: .seconds(30 + 52)),
            ResponseBound(bytes: mebibyte, total: .seconds(120 + 52)),
            ResponseBound(bytes: mebibyte, total: .seconds(60 + 52)),
            ResponseBound(bytes: 51 * mebibyte, total: .seconds(60 + 2_612)),
            ResponseBound(bytes: 4_096 * mebibyte, total: .seconds(60 + 209_716)),
        ])
        #expect(
            ResponseBounds.bound(profile: .transfer, destination: .memory, download: nil, sent: 100 * mebibyte, effect: .nonIdempotentWrite).total
                == .seconds(60 + 5_172))
    }

    /// A read's body of exactly 64 MiB keeps going; one byte more ends it as an unreadable answer, which the sync engine
    /// and every reader take through their growing pause.
    @Test func standardReadPastItsBoundFailsAsTooLarge() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        for _ in 0..<64 {
            exchange.bytes(1 << 20)
        }
        let endingAtTheBound = exchange.ending
        exchange.bytes(1)
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await read.value.failure

        // Assert
        #expect(endingAtTheBound == .running)
        #expect(exchange.ending == .cancelled)
        #expect(failure == .protocolViolation(.tooLarge(limit: 64 << 20)))
    }

    /// A `/sync` body is bounded at 256 MiB: just at it the exchange runs, past it the answer is dropped.
    @Test func syncPastItsBoundFailsAsTooLarge() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let sync = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        for _ in 0..<256 {
            exchange.bytes(1 << 20)
        }
        let endingAtTheBound = exchange.ending
        exchange.bytes(1)
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await sync.value.failure

        // Assert
        #expect(endingAtTheBound == .running)
        #expect(failure == .protocolViolation(.tooLarge(limit: 256 << 20)))
    }

    /// A download is bounded by the server's advertised upload limit and a mebibyte of slack.
    @Test func downloadPastTheAdvertisedLimitFailsAsTooLarge() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let destination = try TestScratch.newFolder(named: "bound").appending(path: "large.bin")
        let uri = try MxcUri("mxc://fabric.test/large")
        let limit = (1 << 20) + 1_000
        let download = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.download(
                DownloadRequest(
                    scope: fixture.scope,
                    download: MediaLocator(generation: .authenticated).download(uri, name: .serverChoice),
                    options: fixture.options(.visible), limit: .advertised(bytes: 1_000)),
                into: DownloadTarget(destination: destination), progress: TransferID(owner: "bound-test", part: .original))
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        exchange.bytes(limit)
        let endingAtTheBound = exchange.ending
        exchange.bytes(1)
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await download.value.failure

        // Assert
        #expect(endingAtTheBound == .running)
        #expect(failure == .protocolViolation(.tooLarge(limit: limit)))
    }

    /// A media read into memory (an agent's attachment read, `GetContentAuthed` sent as a read) is a download, never
    /// the 1 MiB answer of an upload: with no limit of its caller it runs to the 4 GiB fallback and is cut one byte past
    /// it; with its caller's 4 MiB it is cut one byte past that.
    @Test(arguments: [(AnswerLimit.kindBound, 4_096 << 20), (AnswerLimit.atMost(bytes: 4 << 20), 4 << 20)])
    func mediaReadIntoMemoryIsADownload(caller: AnswerLimit, limit: Int) async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let server = try ServerName("fabric.test")
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                GetContentAuthed(serverName: server, mediaId: "large"), scope: fixture.scope,
                options: ReadOptions(base: SendOptions(trace: .random(), answerLimit: caller)))
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        exchange.bytes(limit)
        let endingAtTheBound = exchange.ending
        exchange.bytes(1)
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await read.value.failure

        // Assert
        #expect(endingAtTheBound == .running)
        #expect(failure == .protocolViolation(.tooLarge(limit: limit)))
    }

    /// A download whose server's limit is unknown, or advertised as zero, runs to the 4 GiB fallback, never to the
    /// mebibyte of slack alone.
    @Test(arguments: [DownloadLimit.unadvertised, .advertised(bytes: 0), .advertised(bytes: -5)])
    func downloadWithoutAUsableLimitRunsToTheFallback(limit: DownloadLimit) async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let destination = try TestScratch.newFolder(named: "fallback").appending(path: "large.bin")
        let uri = try MxcUri("mxc://fabric.test/large")
        let download = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.download(
                DownloadRequest(
                    scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(uri, name: .serverChoice),
                    options: fixture.options(.visible), limit: limit),
                into: DownloadTarget(destination: destination), progress: TransferID(owner: "fallback-test", part: .original))
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        exchange.bytes(4_096 << 20)
        let endingAtTheBound = exchange.ending
        exchange.bytes(1)
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await download.value.failure

        // Assert
        #expect(endingAtTheBound == .running)
        #expect(failure == .protocolViolation(.tooLarge(limit: 4_096 << 20)))
    }

    /// A read that trickles a byte every 29 s never meets its 30 s idle deadline, and still ends at its total bound
    /// (30 s + 64 MiB at 20 KiB/s, 3,307 s) from its start, as a lost read; just before, it runs.
    @Test func trickledReadEndsAtItsTotalBound() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()
        exchange.head()

        // Act
        for _ in 0..<114 {
            await fixture.advance(by: .seconds(29))
            exchange.bytes(1)
        }
        await fixture.advance(by: .seconds(3_307 - 114 * 29) - .nanoseconds(1))
        let endingBeforeTheBound = exchange.ending
        await fixture.advance(by: .nanoseconds(1))
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await read.value.failure

        // Assert
        #expect(endingBeforeTheBound == .running)
        #expect(exchange.ending == .cancelled)
        #expect(failure == .connectivity(.lostAfterSend))
    }

    /// A long poll keeps its long first-byte deadline (45 s for a 30 s server timeout) and its 60 s idle deadline, and
    /// a body trickled inside both still ends at its total bound: that deadline plus 256 MiB at 20 KiB/s (13,153 s).
    @Test func trickledLongPollEndsAtItsTotalBound() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let since = try SyncToken("s0")
        let poll = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(
                Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                scope: fixture.scope, options: fixture.options())
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.advance(by: .seconds(44))
        exchange.head()
        for _ in 0..<222 {
            await fixture.advance(by: .seconds(59))
            exchange.bytes(1)
        }
        await fixture.advance(by: .seconds(13_153 - 44 - 222 * 59) - .nanoseconds(1))
        let endingBeforeTheBound = exchange.ending
        await fixture.advance(by: .nanoseconds(1))
        let endingAtTheBound = exchange.ending
        exchange.fail(.networkConnectionLost, start: .started)
        let failure = await poll.value.failure

        // Assert
        #expect(endingBeforeTheBound == .running)
        #expect(endingAtTheBound == .cancelled)
        #expect(failure == .connectivity(.lostAfterSend))
    }
}
