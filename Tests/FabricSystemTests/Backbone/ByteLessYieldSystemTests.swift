import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// A yield cancels the agent's `/sync` that has not received a byte (BB 3.3; BB-A33 part (a), PN-S58; attacks
/// R3-PERFORMANCE-01, R3-PERFORMANCE-10), on a `HostPair`: the old budget test timed the handover on a stopwatch
/// against a real proxy; here the server holds the agent's request and the app must own with no clock moving at all,
/// so a yield that waited for that request (its 30 s long poll, its first-byte deadline) would never end.
@Suite(.scratchDirectory)
struct ByteLessYieldSystemTests {
    /// BB-A33 (a): the server holds the agent's `/sync` (`HeldSync`); an app is launched, and with no clock advanced
    /// from its launch on, the agent cancels that request at the yield and the app owns with exactly the next
    /// generation. The server saw the agent's held request withdrawn, never two of Alice's `/sync`s in flight at once,
    /// and the app's first `/sync` from the position the agent committed; once the server answers again, the app
    /// decrypts Bob's message sent while the request was held.
    @Test(arguments: HeldSync.allCases)
    func yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance(held: HeldSync) async throws {
        try await HostPair.with(named: "byte-less-\(held.rawValue)") { pair in
            // Arrange
            let rig = pair.rig
            let since = try await pair.agent.syncToken(of: pair.alice.key)
            rig.model.holdSyncs(of: pair.alice.user)
            await pair.bob.rotate(pair.direct)
            let message = try await pair.bob.send(text: "sent while held", in: pair.direct)
            if case .pastItsDeadlines = held {
                try await rig.time.advance(member: pair.agent, by: HeldSync.agentAdvance)
            }
            try await pair.agent.settle()
            let elapsedAtLaunch = rig.time.machineElapsed
            let syncsBefore = Self.syncs(of: pair).count

            // Act
            let app = try await rig.launch(.app)
            let generation = try await app.waitForOwning(pair.alice.key, after: pair.first)
            let elapsedAtOwning = rig.time.machineElapsed
            try await app.settle()
            let heldAtLaunch = Self.syncs(of: pair).prefix(syncsBefore).last
            let afterLaunch = Self.syncs(of: pair).dropFirst(syncsBefore)
            rig.model.releaseSyncs(of: pair.alice.user)
            try await pair.settle()
            let states = try await app.eventStates([message], account: pair.alice.key)

            // Assert
            #expect(generation == pair.first + 1)
            #expect(elapsedAtOwning == elapsedAtLaunch)
            #expect(heldAtLaunch?.disposition == .withdrawn)
            #expect(afterLaunch.first?.request.queryValue("since") == since)
            #expect(pair.peakSyncsInFlight == 1)
            #expect(states.map(\.body) == ["sent while held"])
        }
    }

    /// Alice's `/sync` exchanges so far, in arrival order.
    private static func syncs(of pair: HostPair) -> [ServerExchange] {
        pair.rig.server.exchanges(matching: RequestPattern(.get, "/_matrix/client/v3/sync", caller: pair.aliceCaller))
    }
}

/// What the server holds of the agent's `/sync` when the app is launched.
enum HeldSync: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The long poll in flight, as the server holds it.
    case longPoll
    /// The same while the agent's clock moved `agentAdvance` on: past the long poll's timeout and its first-byte
    /// deadline, so the request in flight at the launch is the one the agent sent after giving up on the first.
    case pastItsDeadlines

    /// How far the agent's clock moves in `pastItsDeadlines`: beyond the 30 s timeout plus the 15 s first-byte margin.
    static let agentAdvance = Duration.seconds(90)

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}
