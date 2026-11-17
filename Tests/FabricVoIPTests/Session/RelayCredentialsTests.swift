import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Synchronization
import Testing

/// A call's relay (TURN) credentials are the homeserver's current ones at every ICE restart, and a call that lasts fetches
/// new ones before the ones it holds run out, at a bounded, growing pace while the fetch has not landed. Every order is
/// forced on the registry's manual clock with a stand-in source whose servers and due instant the test sets.
@Suite struct RelayCredentialsTests {
    /// The room of every test.
    private let room = TestIDs.room("relay")

    /// A TURN server entry for `host` with a username of `expiry`.
    private static func relay(_ host: String, expiry: Int) throws -> IceServer {
        IceServer(
            uris: [try IceServerURI(validating: "turn:\(host):3478?transport=udp")],
            credential: .turn(IceCredential(username: "\(expiry):@alice:fabric.test", password: Passphrase("password-\(expiry)"))))
    }

    /// Each restart first hands the session the servers the source holds then, before its offer is made: the second
    /// restart of the call gets the credentials issued after the first.
    @Test func everyRestartGetsTheServersHeldNow() async throws {
        // Arrange
        let source = SettableIceServers(servers: [try Self.relay("192.0.2.1", expiry: 1_000)], time: ManualTimeSource())
        let harness = SessionHarness(source: source)
        await ConnectedCalls.asCallee(harness, in: room)
        let renewed = try Self.relay("192.0.2.1", expiry: 2_000)
        let again = try Self.relay("192.0.2.2", expiry: 3_000)

        // Act
        source.set(servers: [renewed])
        await harness.registry.networkChanged()
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
        source.set(servers: [again])
        await harness.registry.networkChanged()

        // Assert
        let updates = harness.engine.iceServerUpdates
        #expect(updates.map(\.servers) == [[renewed], [again]])
        #expect(updates.allSatisfy { $0.session == ConnectedCalls.media })
        let operations = harness.engine.operations
        for update in updates {
            #expect(operations.indices.contains(update.after) && operations[update.after] == .makeOffer(ConnectedCalls.media, .restart))
        }
    }

    /// The servers the call started with are due again 300 s later: the registry starts a fetch then, not before, and
    /// while the fetch has not landed looks again 30 s and then 60 s later, never at once.
    @Test func callFetchesNewServersBeforeTheHeldOnesRunOut() async throws {
        // Arrange
        let time = ManualTimeSource()
        let source = SettableIceServers(servers: [try Self.relay("192.0.2.1", expiry: 1_000)], time: time, dueIn: .seconds(300))
        let harness = SessionHarness(source: source, time: time)
        await ConnectedCalls.asCallee(harness, in: room)
        let prepared = source.prefetches

        // Act
        var seen: [Int] = []
        for step in [299, 1, 29, 1, 59, 1] as [Int64] {
            await harness.advance(.seconds(step))
            seen.append(source.prefetches - prepared)
        }

        // Assert
        #expect(seen == [0, 1, 1, 2, 2, 3])
    }

    /// Once the fetch has landed with credentials good for another 600 s, the next fetch waits for half their life.
    @Test func freshServersPutTheNextFetchAtHalfTheirLife() async throws {
        // Arrange
        let time = ManualTimeSource()
        let source = SettableIceServers(servers: [try Self.relay("192.0.2.1", expiry: 1_000)], time: time, dueIn: .seconds(300))
        let harness = SessionHarness(source: source, time: time)
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.advance(.seconds(300))
        let first = source.prefetches

        // Act
        source.set(dueIn: .seconds(300))
        await harness.advance(.seconds(30))
        await harness.advance(.seconds(269))
        let beforeHalf = source.prefetches
        await harness.advance(.seconds(1))
        let atHalf = source.prefetches

        // Assert
        #expect(beforeHalf == first)
        #expect(atHalf == first + 1)
    }
}

extension RelayCredentialsTests {
    /// Over the real cache: the call's credentials, issued for 600 s, are fetched again 300 s into the call, by the
    /// registry asking the cache itself (no restart, no other call).
    @Test func registryAsksTheRealCacheForNewCredentialsAtHalfTheirLife() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedTurnServer(answers: [.servers(uris: ["turn:192.0.2.1"], ttl: 600), .servers(uris: ["turn:192.0.2.2"], ttl: 600)])
        let cache = TurnCredentialCache(sender: sender, account: TurnFixture.account, time: time.timeSource)
        let harness = SessionHarness(source: cache, time: time)
        await ConnectedCalls.asCallee(harness, in: TestIDs.room("relay"))
        let atStart = sender.requests

        // Act
        await harness.advance(.seconds(299))
        let before = sender.requests
        await harness.advance(.seconds(1))
        await time.settle()
        let after = sender.requests

        // Assert
        #expect(atStart == 1)
        #expect(before == 1)
        #expect(after == 2)
    }
}

/// An ICE server source a test sets: the servers it hands out, when they are due again on its own clock, and how many
/// fetches the registry started.
final class SettableIceServers: IceServerSource {
    /// The servers, the due instant and the fetches started.
    private let state: Mutex<(servers: [IceServer], due: ClockReading?, prefetches: Int)>
    /// The clock the due instant is read on.
    private let clock: OpenedClock

    /// A source holding `servers`, due `dueIn` from now on `time` (never when nil).
    init(servers: [IceServer], time: ManualTimeSource, dueIn: Duration? = nil) {
        let clock = OpenedClock.continuous(of: time.timeSource)
        self.clock = clock
        state = Mutex((servers, dueIn.map { clock.now.advanced(by: $0) }, 0))
    }

    /// The fetches the registry started.
    var prefetches: Int {
        state.withLock { $0.prefetches }
    }

    /// Replaces the servers.
    func set(servers: [IceServer]) {
        state.withLock { $0.servers = servers }
    }

    /// Puts the due instant `dueIn` from now, as a fetch that landed does.
    func set(dueIn: Duration) {
        let due = clock.now.advanced(by: dueIn)
        state.withLock { $0.due = due }
    }

    /// The servers held now.
    func iceServers() async -> [IceServer] {
        state.withLock { $0.servers }
    }

    /// How long until they are due.
    func untilRefresh() async -> Duration? {
        let now = clock.now
        return state.withLock { $0.due }.map { now.duration(to: $0) }
    }

    /// Counts a started fetch.
    func prefetch() async {
        state.withLock { $0.prefetches += 1 }
    }
}
