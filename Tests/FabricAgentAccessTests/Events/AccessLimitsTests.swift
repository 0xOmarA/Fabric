import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// AA-T12 (agent access 12.2): every bound is a constant in `AccessLimits` with the documented value, the same value its
/// owner enforces, and the bounds agent access enforces itself refuse exactly at their edges.
@Suite(.scratchDirectory)
struct AccessLimitsTests {
    /// A wait of `client` on `connection` for `mention`, which the empty journal never answers before its deadline.
    private static func pendingWait(_ client: ClientKey, connection: Int) -> EventWaitRequest {
        EventWaitRequest(
            client: client, connection: connection, accounts: [AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)],
            kinds: ["mention"], includeMyOwn: false, after: nil, timeout: .seconds(60))
    }

    /// The catalog of the probe kinds.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            ProbeMessage.self
            ProbeMention.self
            MessagesMissingEvent.self
        }
    }

    /// The table of 12.2, and each owner's constant where agent access names it.
    @Test func everyBoundHasItsDocumentedValue() {
        // Arrange
        let mebibyte = 1_024 * 1_024
        let relay = RelayLimits.standard

        // Act
        let table: [Int] = [
            AccessLimits.inboundLine, AccessLimits.outboundLine, AccessLimits.jsonNesting, AccessLimits.connections, AccessLimits.connectionsPerClient,
            AccessLimits.unapprovedConnections, AccessLimits.inFlightPerConnection, AccessLimits.inFlightPerProcess, AccessLimits.waitsPerConnection,
            AccessLimits.waitsPerClient, AccessLimits.waitsPerProcess, AccessLimits.outboundQueue, AccessLimits.retainedLines, AccessLimits.retainedBytes,
            AccessLimits.bridgeUnacknowledged, AccessLimits.subscriptionsPerStream, AccessLimits.listenStreamsPerConnection,
            AccessLimits.legacySubscriptions, AccessLimits.usedConfirmations, AccessLimits.accessRequests, AccessLimits.accountlessActivity,
            AccessLimits.activityPerAccount, AccessLimits.fileTransfersPerConnection, AccessLimits.fileTransfersPerProcess,
            Int(AccessLimits.fileTransferBytes), AccessLimits.rateLimitedClients, AccessLimits.journalRead, AccessLimits.mediaRead,
            AccessLimits.resultCharacters, AccessLimits.unapprovedBuckets, AccessLimits.unapprovedClients,
        ]

        // Assert
        #expect(
            table == [
                5 * mebibyte, 6 * mebibyte, 64, 32, 8, 4, 8, 64, 4, 8, 32, 2 * mebibyte, 40, 256 * 1_024, 256 * 1_024, 32, 4, 32, 1_024, 64, 2_000, 10_000, 1,
                2, 100 * mebibyte, 64, 200, 4 * mebibyte, 48_000, 4, 64,
            ])
        #expect(relay.inboundLineBytes == AccessLimits.inboundLine)
        #expect(relay.retainedLines == AccessLimits.retainedLines)
        #expect(relay.retainedBytes == AccessLimits.retainedBytes)
        #expect(relay.unacknowledgedBytes == AccessLimits.bridgeUnacknowledged)
        #expect(MCPLimits.standard.listenStreams == AccessLimits.listenStreamsPerConnection)
        #expect(MCPLimits.standard.urisPerStream == AccessLimits.subscriptionsPerStream)
        #expect(MCPLimits.standard.legacySubscriptions == AccessLimits.legacySubscriptions)
        #expect(AccessLimits.requestRefresh == .seconds(600))
    }

    /// AA-T12 `everyBoundRefusesAtItsEdge` for the waits (4 per connection, 8 per client, 32 per process): the wait at
    /// each bound is pending, the one past it is `too_many_waits`, and once the deadlines pass none is held.
    @Test func everyBoundRefusesAtItsEdge() async throws {
        // Arrange
        let world = CommandWorld()
        let hub = world.hub(try Self.catalog(), journal: MemoryJournal())
        let clients = try (0..<8).map { index in try ClientKey(bytes: Array(repeating: UInt8(index + 1), count: 16)) }
        var waits: [Task<Result<EventWaitResult, ToolError>, Never>] = []
        let start = { (client: ClientKey, connection: Int) in
            waits.append(
                world.time.activity.root("test.wait") {
                    await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.pendingWait(client, connection: connection)) }
                })
        }
        for _ in 0..<4 {
            start(clients[0], 1)
        }
        await world.time.advance(by: .zero)

        // Act
        let fifthOnConnection = await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.pendingWait(clients[1], connection: 1)) }
        for connection in 2...5 {
            start(clients[0], connection)
        }
        await world.time.advance(by: .zero)
        let ninthOfClient = await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.pendingWait(clients[0], connection: 6)) }
        for index in 1..<7 {
            for slot in 0..<4 {
                start(clients[index], 10 + index * 4 + slot)
            }
        }
        await world.time.advance(by: .zero)
        let pendingAtTheProcessBound = await hub.pendingCount
        let thirtyThird = await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.pendingWait(clients[7], connection: 99)) }
        await world.time.advance(by: .seconds(60))
        var answered = 0
        for wait in waits {
            if case .success = await wait.value {
                answered += 1
            }
        }

        // Assert
        #expect(fifthOnConnection.failure?.code == "too_many_waits")
        #expect(ninthOfClient.failure?.code == "too_many_waits")
        #expect(pendingAtTheProcessBound == 32)
        #expect(thirtyThird.failure?.code == "too_many_waits")
        #expect(answered == 32)
        #expect(await hub.pendingCount == 0)
    }

    /// The journal-read bound (200 arrivals a read): 450 arrivals that match no waiter are read in three reads of at most
    /// 200, and the cursor moves past all of them.
    @Test func journalIsReadTwoHundredArrivalsAtATime() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(
            EventWaitRequest(
                client: AccessWorld.client, connection: 1, accounts: [AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)],
                kinds: ["mention"], includeMyOwn: false, after: nil, timeout: .zero))
        for _ in 0..<450 {
            journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        }
        let readsBefore = journal.readLimits.count

        // Act
        let result = try await hub.wait(
            EventWaitRequest(
                client: AccessWorld.client, connection: 1, accounts: [AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)],
                kinds: ["mention"], includeMyOwn: false, after: start.cursor, timeout: .zero))
        let reads = Array(journal.readLimits.dropFirst(readsBefore))

        // Assert
        #expect(result.events.isEmpty)
        #expect(reads == [200, 200, 200])
    }

    /// The media-read bound (9, 12.2): an attachment of exactly 4 MiB is read and one byte more is `too_large` with its
    /// size before anything is read; a second read waits until the first ends.
    @Test func mediaReadsRunOneAtATimeWithinTheirBound() async throws {
        // Arrange
        let world = CommandWorld()
        let gate = MediaReadGate()
        let clock = OpenedClock.continuous(of: world.time.timeSource)
        let edge = Int64(AccessLimits.mediaRead)
        let first = world.time.activity.root("test.media.first") {
            await EventHubTests.attempt { () throws(ToolError) in
                try await gate.read(size: edge) { () async throws(ToolError) -> String in
                    try? await clock.sleep(for: .seconds(1))
                    return "first"
                }
            }
        }
        await world.time.advance(by: .zero)

        // Act
        let over = await EventHubTests.attempt { () throws(ToolError) in try await gate.read(size: edge + 1) { () async throws(ToolError) -> String in "over" } }
        let second = world.time.activity.root("test.media.second") {
            await EventHubTests.attempt { () throws(ToolError) in try await gate.read(size: 1) { () async throws(ToolError) -> String in "second" } }
        }
        await world.time.advance(by: .milliseconds(999))
        let readingBeforeTheFirstEnds = await gate.isReading
        await world.time.advance(by: .milliseconds(1))
        let results = [try await first.value.get(), try await second.value.get()]

        // Assert
        #expect(over.failure?.code == "too_large")
        #expect(readingBeforeTheFirstEnds)
        #expect(results == ["first", "second"])
        #expect(await gate.isReading == false)
    }

    /// `UnapprovedCalls`' memory bounds (12.2): 65 unapproved clients leave 64 remembered, with 64 refusal counts, the
    /// least recently seen dropped; five connections leave four buckets.
    @Test func unapprovedMemoryStaysWithinItsBounds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let calls = UnapprovedCalls(time: time.timeSource, sink: RecordingRequests())

        // Act
        for index in 0..<65 {
            _ = await calls.admit(AccessWorld.measured("client\(index)"), declaredName: nil, connection: index % 5 + 1)
            _ = await calls.refused(AccessWorld.measured("client\(index)").key, tool: "no_arguments", code: "client_not_approved")
            await time.advance(by: .seconds(1))
        }
        let remembered = await calls.remembered

        // Assert
        #expect(remembered == RememberedCounts(
                    clients: AccessLimits.unapprovedClients, connections: AccessLimits.unapprovedBuckets, refusingClients: AccessLimits.unapprovedClients))
    }
}

extension AccessLimitsTests {
    /// The second approved client.
    private static let otherClient = ClientKey(sha256Digest: Array(repeating: 9, count: 32))

    /// Standings: `approved` and `other` approved, `stranger0` to `stranger5` not approved, `denied` denied; any other
    /// name is unidentifiable.
    private static func standings() throws -> FixedGrants {
        let other = AccessGrant(
            client: otherClient, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .read, consentedClasses: [], generation: 1)
        var standings: [String: ClientStanding] = [
            "approved": AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            "other": .approved(try #require(ApprovedClient(key: otherClient, grants: [other], name: "Test Client"))),
            "denied": .denied(ClientKey(sha256Digest: Array(repeating: 40, count: 32))),
        ]
        for index in 0..<6 {
            standings["stranger\(index)"] = .notApproved(ClientKey(sha256Digest: Array(repeating: UInt8(20 + index), count: 32)))
        }
        return FixedGrants(standings: standings)
    }

    /// What an admission answered, as text a test compares.
    private static func text(_ admission: ConnectionAdmission) -> String {
        switch admission {
        case .serve: "serve"
        case .close(let reason): "close \(reason)"
        }
    }

    /// AA-T12 for the connection bounds `ConnectionBounds` counts (12.2: 8 per client, 4 not approved in total): a
    /// client's ninth connection and the fifth unapproved one are closed with `tooManyConnections`, while another
    /// approved client is still served; a closed connection gives its slot back, and nothing is held once all ended.
    @Test func connectionsPastTheirBoundsAreClosed() async throws {
        // Arrange
        let bounds = ConnectionBounds(grants: try Self.standings())
        var connection = 0
        let peer = { (name: String) -> PeerContext in
            connection += 1
            return AccessWorld.peer(name, connection: connection)
        }
        var served: [PeerContext] = []

        // Act
        var firstEight: [String] = []
        for _ in 0..<8 {
            let next = peer("approved")
            firstEight.append(Self.text(await bounds.admit(next)))
            served.append(next)
        }
        let ninthOfClient = Self.text(await bounds.admit(peer("approved")))
        var unapprovedFour: [String] = []
        for name in ["stranger0", "stranger1", "denied", "unknown"] {
            let next = peer(name)
            unapprovedFour.append(Self.text(await bounds.admit(next)))
            served.append(next)
        }
        let fifthUnapproved = Self.text(await bounds.admit(peer("stranger2")))
        let otherApproved = peer("other")
        let otherServed = Self.text(await bounds.admit(otherApproved))
        served.append(otherApproved)
        await bounds.release(served[9])
        let afterOneClosed = Self.text(await bounds.admit(peer("stranger3")))
        let atTheBounds = await bounds.counted
        for context in served {
            await bounds.release(context)
        }
        await bounds.release(AccessWorld.peer("stranger4", connection: 999))
        let leftOver = await bounds.counted

        // Assert
        #expect(firstEight == Array(repeating: "serve", count: AccessLimits.connectionsPerClient))
        #expect(ninthOfClient == "close tooManyConnections")
        #expect(unapprovedFour == Array(repeating: "serve", count: AccessLimits.unapprovedConnections))
        #expect(fifthUnapproved == "close tooManyConnections")
        #expect(otherServed == "serve")
        #expect(afterOneClosed == "serve")
        #expect(atTheBounds == ConnectionCounts(served: 13, unapproved: 4, clients: 5))
        #expect(leftOver == ConnectionCounts(served: 1, unapproved: 1, clients: 1))
    }

    /// The transport gives a served connection's slot back once it ended, and never one it refused: a connection
    /// server whose admission serves releases its peer once after the peer went away; one whose admission closes it
    /// releases nothing.
    @Test func endedConnectionReleasesItsSlotOnce() async throws {
        // Arrange
        let released = Mutex<[Int]>([])
        let release: @Sendable (PeerContext) async -> Void = { peer in released.withLock { $0.append(peer.connection) } }
        let handler = AccessWorld.server(try Self.catalog(), standing: AccessWorld.aliceAndBob, facts: FixedFacts(accounts: [:], rooms: [:]))
        let servedConnection = HelloThenGone()
        let refusedConnection = HelloThenGone()

        // Act
        await ConnectionServer(connection: servedConnection, handler: handler, limits: .standard, number: 7, admit: { _ in .serve }, release: release).run()
        await ConnectionServer(
            connection: refusedConnection, handler: handler, limits: .standard, number: 8, admit: { _ in .overConnectionBound }, release: release
        ).run()

        // Assert
        #expect(released.withLock { $0 } == [7])
        #expect(refusedConnection.closedWith == [.tooManyConnections])
        #expect(servedConnection.closedWith == [])
    }
}

/// A connection whose bridge sends its hello and goes away, recording how the server closed it.
private final class HelloThenGone: MCPConnection {
    /// The hello, then the end.
    let frames: AsyncStream<BridgeFrame>
    /// The reasons the server closed it with.
    private let closes = Mutex<[CloseReason]>([])

    /// A connection that has already sent its hello and finished.
    init() {
        let (frames, input) = AsyncStream.makeStream(of: BridgeFrame.self)
        input.yield(.hello(BridgeHello(mode: .standard, parent: 1234, relay: RelayIdentity.random(), resumed: false)))
        input.finish()
        self.frames = frames
    }

    /// The approved test client.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        PeerMeasurement(principal: TestPrincipal(name: "approved"))
    }

    /// Nothing reads what the server sends.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {}

    /// Records the reason.
    func close(_ reason: CloseReason) async {
        closes.withLock { $0.append(reason) }
    }

    /// The reasons, in order.
    var closedWith: [CloseReason] {
        closes.withLock { $0 }
    }
}

extension Result {
    /// The failure, or `nil` for a success.
    var failure: Failure? {
        guard case .failure(let error) = self else {
            return nil
        }
        return error
    }
}
