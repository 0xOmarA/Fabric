import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// The rests of one member a `HostPair` reaches hold the member's rest rule (docs/TESTING.md 2 "Processes",
/// CR-W13-168): a member counts as settled while its requests are on the wire, so `present(on:)`, which moves the
/// member's clock once it settled, and `settleAroundTheCut(_:)`, which a yield waits on before it launches the app, must
/// each fail while a request of the member's has not reached the server, rather than move its clock past it or hand
/// the account over beside it. Each test holds the agent's next `/sync` at a gate no activity tracks, between its
/// coordinator and the server (`HandOffGate`), as an untracked hand-off would.
@Suite(.scratchDirectory)
struct HostPairRestTests {
    /// The path the gate holds: Alice's sync, which the agent sends again once a delivery answered its long poll.
    static let sync = "/_matrix/client/v3/sync"

    /// A presentation pass on the agent while its next `/sync` is held before the server fails at the agent's settle,
    /// with exactly one exchange on its wire more than the server holds of it, and its clock has not moved; once the
    /// gate sends the request on, the pair settles.
    @Test func presentationPassOnAMemberWithARequestHeldBeforeTheServerFailsBeforeItsClockMoves() async throws {
        let gate = HandOffGate()
        try await HostPair.with(named: "pair-present-hand-off", agentTransport: { gate.transport(over: $0) }) { pair in
            // Arrange
            gate.close(holding: Self.sync)
            _ = try await pair.deliver("held")
            let clockBefore = pair.agent.time.continuous.now

            // Act
            let refusal = await Self.refusal { try await pair.present(on: pair.agent) }
            let atTheRefusal = pair.agent.exchanges
            let clockAfter = pair.agent.time.continuous.now
            let held = gate.heldCount
            let released = gate.open()
            try await pair.settle()

            // Assert
            #expect(refusal == .refused(.exchangesUnmatched([atTheRefusal])))
            #expect(atTheRefusal.onTheWire == atTheRefusal.heldByServer + 1)
            #expect(clockAfter == clockBefore)
            #expect(held == 1)
            #expect(released == 1)
            #expect(pair.agent.exchanges.match == .matched)
        }
    }

    /// The settle around a cut, on the agent while its next `/sync` is held before the server, fails with exactly one
    /// exchange on its wire more than the server holds of it; once the gate sends the request on, it returns.
    @Test func settleAroundTheCutOfAMemberWithARequestHeldBeforeTheServerFails() async throws {
        let gate = HandOffGate()
        try await HostPair.with(named: "pair-cut-hand-off", agentTransport: { gate.transport(over: $0) }) { pair in
            // Arrange
            gate.close(holding: Self.sync)
            _ = try await pair.deliver("held")

            // Act
            let refusal = await Self.refusal { try await pair.settleAroundTheCut(pair.agent) }
            let atTheRefusal = pair.agent.exchanges
            let held = gate.heldCount
            let released = gate.open()
            let after = await Self.refusal { try await pair.settleAroundTheCut(pair.agent) }
            try await pair.settle()

            // Assert
            #expect(refusal == .refused(.exchangesUnmatched([atTheRefusal])))
            #expect(atTheRefusal.onTheWire == atTheRefusal.heldByServer + 1)
            #expect(held == 1)
            #expect(released == 1)
            #expect(after == .rested)
        }
    }

    /// How `rest`, a rest of one member, ended.
    static func refusal(_ rest: () async throws -> Void) async -> MemberRestEnd {
        do {
            try await rest()
            return .rested
        } catch let failure as RigFailure {
            return .refused(failure)
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// How a rest of one member of a `HostPair` ended.
enum MemberRestEnd: Sendable, Equatable {
    /// It returned.
    case rested
    /// The rig refused it.
    case refused(RigFailure)
    /// It failed otherwise, as described.
    case failed(String)
}
