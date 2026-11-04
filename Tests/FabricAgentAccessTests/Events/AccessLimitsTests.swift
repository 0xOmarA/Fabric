import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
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

    /// `UnapprovedCalls`' memory bounds (12.2): 65 unapproved clients leave 64 remembered, the least recently seen
    /// dropped; five connections leave four buckets.
    @Test func unapprovedMemoryStaysWithinItsBounds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let calls = UnapprovedCalls(time: time.timeSource, sink: RecordingRequests())

        // Act
        for index in 0..<65 {
            _ = await calls.admit(AccessWorld.measured("client\(index)"), declaredName: nil, connection: index % 5 + 1)
            await time.advance(by: .seconds(1))
        }
        let remembered = await calls.remembered

        // Assert
        #expect(remembered == RememberedCounts(clients: AccessLimits.unapprovedClients, connections: AccessLimits.unapprovedBuckets))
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
