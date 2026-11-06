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

/// Deadlines and network epochs on the wire (C52, C82; attacks R1-P1, R1-P11, R2-PERFORMANCE-03,
/// R3-PERFORMANCE-01): the real coordinator talks to tuwunel through the fault proxy, which withholds,
/// black-holes and throttles answers; the test plays the sync engine, reissuing at once whenever the
/// coordinator reports `networkChanged`. "At once" and "within one second" are read on the coordinator's own clocks,
/// which only the test moves: the cancel and the reissue take none of their time, whatever the machine's load.
@Suite(.scratchDirectory)
struct EpochIntegrationTests {
    /// A long poll stuck on a stale connection (black-holed, never reset) is cancelled by a wake and its
    /// reissue reaches the server and is answered within one second: no time of the coordinator's clocks passes in
    /// between, and the proxy counted both continuations.
    @Test
    func wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond() async throws {
        try await NetFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .blackHole, times: 1)
            async let stuck = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
            try await fixture.proxy.awaitPending(.blackHoles, .exactly(1))

            // Act
            let wokeAt = fixture.clocks.continuous.now
            await fixture.observe(.wake)
            let stuckFailure = await stuck.networkFailure
            let answer = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .zero, profile: .longPoll(serverTimeout: .zero, attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
            let elapsed = wokeAt.duration(to: fixture.clocks.continuous.now)
            let continuations = try await fixture.syncContinuations()

            // Assert
            #expect(stuckFailure == .connectivity(.networkChanged))
            #expect(elapsed == .zero)
            #expect(answer.networkFailure == nil)
            #expect(continuations == 2)
        }
    }

    /// A computed `/sync` (`timeout=0`) whose first byte the server takes 90 s to produce is never cut: its
    /// first-byte deadline is 120 s, and it completes as one request (attack R1-P1).
    @Test
    func computedRequestSurvivesNinetySecondFirstByte() async throws {
        try await NetFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent, query: ["timeout": "0"]), .delay(.seconds(90), at: .firstByte), times: 1)
            async let catchUp = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await fixture.proxy.awaitPending(.waiting, .exactly(1))

            // Act
            for _ in 0..<18 {
                try await fixture.proxy.advanceClock(by: .seconds(5))
                await fixture.advance(by: .seconds(5), step: .seconds(1))
            }
            let answer = await catchUp
            let initialSyncs = try await fixture.proxy.counters().sync(token: fixture.alice.accessToken, since: .absent)?.total

            // Assert
            #expect(answer.networkFailure == nil)
            #expect((try? answer.get()).map { (try? nextBatch(of: $0.value)) != nil } == true)
            #expect(initialSyncs == 1)
        }
    }

    /// A computed `/sync` still waiting for its first byte when the primary interface changes 15 s in is
    /// cancelled at the epoch (2 s later) and reissued on a new connection within one second (no time of the
    /// coordinator's clocks passes after the epoch); the proxy sees two continuations and the second answer is applied
    /// (attack R3-PERFORMANCE-01).
    @Test
    func interfaceChangeReissuesByteLessComputedRequestAtOnce() async throws {
        try await NetFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .delay(.seconds(90), at: .firstByte), times: 1)
            async let computing = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await fixture.proxy.awaitPending(.waiting, .exactly(1))
            try await fixture.proxy.advanceClock(by: .seconds(15))
            await fixture.advance(by: .seconds(15), step: .seconds(1))

            // Act
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en7")))
            await fixture.advance(by: .seconds(2), step: .milliseconds(100))
            let epochAt = fixture.clocks.continuous.now
            let cancelled = await computing.networkFailure
            let reissued = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            let elapsed = epochAt.duration(to: fixture.clocks.continuous.now)

            // Assert
            #expect(cancelled == .connectivity(.networkChanged))
            #expect(elapsed == .zero)
            #expect(try await fixture.syncContinuations() == 2)
            #expect((try? reissued.get()).map { (try? nextBatch(of: $0.value)) != nil } == true)
            #expect(await fixture.coordinator.currentEpoch.value == 1)
        }
    }

    /// A computed `/sync` issued before the Mac slept, black-holed by a connection that died meanwhile, is
    /// cancelled at the wake and reissued within one second, no time of the coordinator's clocks passing after the wake
    /// (attack R2-PERFORMANCE-03).
    @Test
    func wakeCancelsComputedRequestIssuedBeforeSleep() async throws {
        try await NetFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .blackHole, times: 1)
            async let beforeSleep = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await fixture.proxy.awaitPending(.blackHoles, .exactly(1))

            // Act
            await fixture.clocks.sleepMachine(for: .seconds(40))
            let wokeAt = fixture.clocks.continuous.now
            await fixture.observe(.wake)
            let cancelled = await beforeSleep.networkFailure
            let reissued = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            let elapsed = wokeAt.duration(to: fixture.clocks.continuous.now)

            // Assert
            #expect(cancelled == .connectivity(.networkChanged))
            #expect(elapsed == .zero)
            #expect(reissued.networkFailure == nil)
            #expect(try await fixture.syncContinuations() == 2)
        }
    }

    /// A path that flaps (a VPN rekey changing the primary interface) while a `/sync` catch-up and a media download
    /// flow restarts neither, while a byte-less read held by the server is cancelled at every epoch and reissued at
    /// once (attack R1-P11). The proxy throttles both bodies on its virtual clock, one step of 400 bytes per 100 ms of
    /// that clock, so they flow only when the test lets them: every cycle flips the path, moves the coordinator's
    /// clocks past the 2 s debounce (the epoch), lets one throttle step through and awaits it on the coordinator's
    /// progress board, so each epoch finds both bodies with bytes received within the last 2.2 s of its clock, as a
    /// flowing body has. The capabilities read is black-holed, and each cycle awaits it at the proxy before the flip.
    /// After the cycles the rest of both bodies goes in one advance: one sync and one download request in all, both
    /// byte-exact, one epoch per flip and the wake that ends the reissues, and one cancelled read per epoch.
    @Test
    func epochChangeDuringAFlowingBodyNeverRestartsIt() async throws {
        try await NetFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            let padding = String(repeating: "x", count: 20_000)
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present),
                .replace(ReplacementResponse(status: 200, body: .json(["next_batch": "s-padded", "fabric_padding": .string(padding)])), forward: .after),
                times: 1)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .throttle(bytesPerSecond: 4_000), times: 1)
            let media = Data((0..<20_000).map { UInt8($0 % 251) })
            let uri = try await fixture.upload(media)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v1/media/download/"), .throttle(bytesPerSecond: 4_000), times: 1)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/capabilities$"), .blackHole)
            let destination = try TestScratch.newFolder(named: "flap").appending(path: "download.bin", directoryHint: .notDirectory)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let syncOptions = fixture.options()
            let downloadOptions = fixture.options(.visible)
            let flips = 3

            // Act
            async let catchUp = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: syncOptions)
            }
            async let download = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.download(
                    DownloadRequest(scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(uri, name: .serverChoice), options: downloadOptions),
                    into: DownloadTarget(destination: destination), progress: TransferID(owner: "flap", part: .original))
            }
            var received = FlowingTotals(sync: try await Self.bytes(of: syncOptions.trace, above: 0, fixture), download: try await Self.bytes(of: downloadOptions.trace, above: 0, fixture))
            async let reissues = Self.reissueWhileCancelled(fixture)
            for cycle in 0..<flips {
                try await fixture.proxy.awaitPending(.blackHoles, .exactly(cycle + 1))
                await fixture.observe(.pathSatisfied(PrimaryInterface(name: cycle % 2 == 0 ? "utun9" : "en0")))
                await fixture.advance(by: .milliseconds(2_200), step: .milliseconds(100))
                try await fixture.proxy.advanceClock(by: .milliseconds(100))
                received = FlowingTotals(
                    sync: try await Self.bytes(of: syncOptions.trace, above: received.sync, fixture),
                    download: try await Self.bytes(of: downloadOptions.trace, above: received.download, fixture))
            }
            try await fixture.proxy.awaitPending(.blackHoles, .exactly(flips + 1))
            try await fixture.proxy.advanceClock(by: .seconds(60))
            let syncAnswer = await catchUp
            let downloadAnswer = await download
            try await fixture.proxy.clearRules()
            await fixture.observe(.wake)
            let cancelled = await reissues
            let counters = try await fixture.proxy.counters()
            let epoch = await fixture.coordinator.currentEpoch.value

            // Assert
            #expect(syncAnswer.networkFailure == nil)
            #expect((try? syncAnswer.get()).map { Self.body($0.value, contains: padding) } == true)
            #expect(downloadAnswer.networkFailure == nil)
            #expect((try? Data(contentsOf: destination)) == media)
            #expect(counters.sync(token: fixture.alice.accessToken, since: .present)?.total == 1)
            #expect(counters.requests.filter { $0.key.hasPrefix("GET /_matrix/client/v1/media/download/") }.values.reduce(0, +) == 1)
            #expect(epoch == flips + 1)
            #expect(cancelled == flips + 1)
        }
    }

    /// Plays the sync engine's reaction to epochs for a byte-less read: reissue at once on `networkChanged`, stop on
    /// any other outcome; returns how many times it was cancelled.
    static func reissueWhileCancelled(_ fixture: NetFixture) async -> Int {
        var cancelled = 0
        while true {
            let answer = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            guard answer.networkFailure == .connectivity(.networkChanged) else {
                return cancelled
            }
            cancelled += 1
        }
    }

    /// The first total of response bytes the coordinator's board publishes for `trace` above `received`: the board
    /// is a tracked stream that replays its latest total, so this returns as soon as the bytes are in, never on a poll.
    static func bytes(of trace: TraceID, above received: Int, _ fixture: NetFixture) async throws -> Int {
        for await bytes in fixture.coordinator.progress.receivedBytes(of: trace) where bytes.total > received {
            return bytes.total
        }
        throw NetTestFailure.progressEnded
    }

    /// Whether a `/sync` answer carries `padding` as its `fabric_padding`.
    static func body(_ body: RawResponseBody, contains padding: String) -> Bool {
        guard case .memory(let bytes) = body.body, let document = try? JSONDocument.parse(bytes) else {
            return false
        }
        return (try? document.root.decode(String.self, at: "fabric_padding")) == padding
    }

    /// An initial `/sync` and its `next_batch`.
    static func initialSync(_ fixture: NetFixture) async throws -> SyncToken {
        let answer = await netOutcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        switch answer {
        case .success(let received): return try nextBatch(of: received.value)
        case .failure(let failure): throw NetTestFailure.unexpected(failure)
        }
    }
}

/// The response bytes the coordinator received for the two flowing bodies.
private struct FlowingTotals {
    /// The catch-up's.
    let sync: Int
    /// The download's.
    let download: Int
}
