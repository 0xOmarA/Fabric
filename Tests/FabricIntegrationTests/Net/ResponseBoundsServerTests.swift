import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// What a server that never stops answering, or answers a byte at a time, can do to the app (hostile-input audit A11,
/// `ResponseBounds`): the in-memory server's answers go through FabricNet's own response collection, as URL loading
/// hands them over, and a cancelled exchange gets no further delivery. An answer of exactly its bound is read; one past
/// it is dropped with no more than the bound and one delivery ever held; a body that keeps trickling ends at its total
/// bound.
@Suite(.scratchDirectory)
struct ResponseBoundsServerTests {
    /// The discovery request whose bound is 1 MiB.
    static let versions = RequestPattern(.get, "/_matrix/client/versions")
    /// The standard read whose bound is 64 MiB and 3,307 s (30 s and 64 MiB at 20 KiB/s).
    static let capabilities = RequestPattern(.get, "/_matrix/client/v3/capabilities")

    /// A `/versions` answer of exactly 1 MiB decodes; the same answer one byte longer fails as too large, unread.
    @Test func answerAtItsBoundIsReadAndOneByteMoreIsDropped() async throws {
        // Arrange
        let world = try BoundsWorld()
        world.server.enqueue(.response(Self.versionsAnswer(bytes: 1 << 20)), for: Self.versions)
        world.server.enqueue(.response(Self.versionsAnswer(bytes: (1 << 20) + 1)), for: Self.versions)

        // Act
        let atTheBound = await world.read(GetVersions())
        let pastTheBound = await world.read(GetVersions())

        // Assert
        #expect(atTheBound == nil)
        #expect(pastTheBound == .protocolViolation(.tooLarge(limit: 1 << 20)))
    }

    /// A read the server answers with 96 MiB (an answer that would go on) is cut at its 64 MiB bound: the app never
    /// holds more than the bound and one 64 KiB delivery of it, and the caller learns an unreadable answer.
    @Test func endlessAnswerIsCutAtItsBoundWithMemoryNearTheBound() async throws {
        // Arrange
        let world = try BoundsWorld()
        let endless = ServerResponse(status: 200, body: .bytes([UInt8](repeating: 0x20, count: 96 << 20), contentType: "application/json"))
        world.server.enqueue(.response(endless), for: Self.capabilities)

        // Act
        let failure = await world.read(GetCapabilities())
        let peak = world.census.heldBytes(CensusName("net.responseBody")).peak

        // Assert
        #expect(failure == .protocolViolation(.tooLarge(limit: 64 << 20)))
        #expect(peak <= (64 << 20) + 2 * AnswerCollection.deliveryBytes)
        #expect(peak >= 64 << 20)
    }

    /// A server that sends one byte a second never lets the 30 s idle deadline pass, and the read still ends at its
    /// total bound, 3,307 s after it started, as a lost read; a second before, it is still waiting. The clock then runs past the
    /// whole body's 4,000 seconds, so a read the bound did not end completes instead of hanging the test.
    @Test func answerTrickledAByteASecondEndsAtTheTotalBound() async throws {
        // Arrange
        let world = try BoundsWorld()
        world.server.enqueue(.response(Self.versionsAnswer(bytes: 4_000)), for: Self.capabilities)
        world.server.pace(Self.capabilities, try BodyPacing(firstByte: .seconds(1), bytesPerSecond: 1))
        let read = Activity.untracked.root("bounds.read") { await world.read(GetCapabilities()) }
        _ = await world.server.awaitRequest(Self.capabilities)

        // Act
        await world.time.advance(by: .seconds(3_306))
        let onTheWireBefore = world.coordinator.exchangesInFlight
        await world.time.advance(by: .seconds(1))
        let onTheWireAfter = world.coordinator.exchangesInFlight
        await world.time.advance(by: .seconds(4_000))
        let failure = await read.value

        // Assert
        #expect(onTheWireBefore == 1)
        #expect(onTheWireAfter == 0)
        #expect(failure == .connectivity(.lostAfterSend))
    }

    /// A `/versions` answer padded to exactly `bytes`.
    static func versionsAnswer(bytes: Int) -> ServerResponse {
        let head = #"{"versions":["v1.11"],"pad":""#
        let tail = #""}"#
        let pad = String(repeating: "x", count: bytes - head.utf8.count - tail.utf8.count)
        return ServerResponse(status: 200, body: .bytes(Array((head + pad + tail).utf8), contentType: "application/json"))
    }
}

/// A coordinator over one in-memory server on one manual clock, its answers collected as URL loading collects them.
private struct BoundsWorld {
    /// The clock of both.
    let time = ManualTimeSource()
    /// The server.
    let server: MemoryHomeserver
    /// The census the collection counts held body bytes in.
    let census = ResourceCensus.standalone()
    /// The coordinator.
    let coordinator: RequestCoordinator
    /// The account's scope.
    let scope: RequestScope

    /// A world at `example.org`.
    init() throws {
        server = MemoryHomeserver(time: time)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: "https://example.org")),
                credentials: StaticToken(token: AccessToken("token-1")),
                transport: MemoryTransport(servers: ["example.org": server], collection: .urlLoading(AnswerCollection(census: census))),
                time: time.timeSource, spill: .memoryOnly))
        scope = .account(account)
    }

    /// Reads `endpoint`: `nil` when it succeeded, else its failure.
    func read<E: Endpoint>(_ endpoint: E) async -> NetworkFailure? where E.Response: Sendable {
        let outcome = await netOutcome { () async throws(NetworkFailure) in
            try await coordinator.send(endpoint, scope: scope, options: SendOptions(trace: .random()))
        }
        switch outcome {
        case .success: return nil
        case .failure(let failure): return failure
        }
    }
}
