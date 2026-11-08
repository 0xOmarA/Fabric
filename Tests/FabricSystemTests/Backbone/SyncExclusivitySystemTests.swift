import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// One `/sync` in flight per account across every kind of owner change (BB 3.4, 3.5, BB-A6; EI 1.2), on a `HostPair`:
/// the transitions the old test drove fifty times on wall-clock pauses, each one once per round, with Bob's traffic
/// through the sync gate before each.
@Suite(.scratchDirectory)
struct SyncExclusivitySystemTests {
    /// BB-A6: an app launched (the agent yields), the app quitting, an app launched again, the app dying, and the
    /// agent restarted, twice over, with a batch of Bob's (a new room key over Olm, an encrypted and a plain message)
    /// before each transition: the server never had two `/sync`s of Alice's device in flight at once, every owner
    /// change took exactly the next generation, and the last owner holds every message placed once, each encrypted one
    /// decrypted, with no one-time key claimed.
    @Test func handoversKeepAtMostOneSyncInFlight() async throws {
        try await HostPair.with(named: "sync-exclusive") { pair in
            // Arrange
            var agent = pair.agent
            var app: RigHost?
            var generations = [pair.first]
            var deliveries: [Delivery] = []
            let rounds = 2

            // Act
            for round in 0..<rounds {
                for (step, transition) in OwnerTransition.round.enumerated() {
                    deliveries.append(try await pair.deliver("round \(round) step \(step)"))
                    try await pair.settle()
                    let previous = generations[generations.count - 1]
                    switch transition {
                    case .appLaunched:
                        let launched = try await pair.rig.launch(.app)
                        app = launched
                        generations.append(try await launched.waitForOwning(pair.alice.key, after: previous))
                    case .appQuit, .appDied:
                        let leaving = try #require(app)
                        if case .appQuit = transition {
                            try await leaving.quit()
                        } else {
                            try await leaving.abandon()
                        }
                        app = nil
                        generations.append(try await agent.waitForOwning(pair.alice.key, after: previous))
                    case .agentRestarted:
                        try await agent.quit()
                        agent = try await pair.rig.launch(.agent)
                        generations.append(try await agent.waitForOwning(pair.alice.key, after: previous))
                    }
                    try await pair.settle()
                }
            }
            let states = try await agent.eventStates(deliveries.flatMap(\.events), account: pair.alice.key)

            // Assert
            #expect(pair.peakSyncsInFlight == 1)
            #expect(generations == Array(pair.first...(pair.first + Int64(rounds * OwnerTransition.round.count))))
            #expect(states.map(\.placements) == Array(repeating: 1, count: deliveries.count * 2))
            #expect(states.map(\.body) == deliveries.flatMap(\.decryptedBodies))
            #expect(pair.claims == 0)
        }
    }
}

/// One owner change of `handoversKeepAtMostOneSyncInFlight`.
enum OwnerTransition: Sendable, Equatable {
    /// An app is launched and the agent yields to it.
    case appLaunched
    /// The app quits and the agent standing by owns.
    case appQuit
    /// The app dies (`abandon()`, the rig's kill) and the agent standing by owns.
    case appDied
    /// The agent quits while it owns and a new agent is launched.
    case agentRestarted

    /// One round: every transition, the app launched before each of its ends.
    static let round: [OwnerTransition] = [.appLaunched, .appQuit, .appLaunched, .appDied, .agentRestarted]
}
