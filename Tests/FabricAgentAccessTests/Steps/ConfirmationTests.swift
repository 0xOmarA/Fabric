import FabricAPI
import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// AA-T6's confirmation legs (agent access 4.7, 4.8, 7.4): a confirmation's token or `requestState` is bound to the
/// client, tool, argument digest, expiry and agent start epoch, accepted once, refused after a restart, and a full used
/// set answers `busy` with nothing evicted; the re-run body submits exactly once; a declined, dismissed or unconfirmed
/// answer submits nothing in either era; no form request asks for a secret.
@Suite(.scratchDirectory)
struct ConfirmationTests {
    /// A server for alice under Read and Send with the confirm probe.
    private static func server(_ world: CommandWorld, confirmations: ConfirmationLedger? = nil) throws -> AccessServer {
        let other = ClientKey(sha256Digest: Array(repeating: 9, count: 32))
        let otherGrant = AccessGrant(
            client: other, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend, consentedClasses: Set(ActionClass.allCases),
            generation: 1)
        let standings: [String: ClientStanding] = [
            "approved": AccessWorld.sender, "other": .approved(try #require(ApprovedClient(key: other, grants: [otherGrant], name: "Test Client"))),
        ]
        return world.server(
            try AccessCatalog {
                ConfirmProbe.self
                ConfirmProbeTwin.self
            }, standings: standings, facts: FixedFacts(accounts: [:], rooms: [:]),
            confirmations: confirmations ?? world.confirmations)
    }

    /// The arguments of a call labelled `label`, with `token` as `confirmation` when given.
    private static func arguments(_ label: String, token: String? = nil) -> String {
        guard let token else {
            return #"{"label":"\#(label)","wait_seconds":0}"#
        }
        return #"{"label":"\#(label)","wait_seconds":0,"confirmation":"\#(token)"}"#
    }

    /// A request that declared no elicitation gets `confirmation_required` with a token and nothing submitted; the call
    /// again with the token submits once; the same token a second time asks again and submits nothing more.
    @Test func tokenFallbackSubmitsOnceAndAReplayAsksAgain() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)

        // Act
        let confirmed = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 2), for: AccessWorld.peer())
        let replayed = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 3), for: AccessWorld.peer())

        // Assert
        #expect(first.errorCode == "confirmation_required")
        #expect(confirmed.state == "queued")
        #expect(replayed.errorCode == "confirmation_required")
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// A token used with other arguments, or by another client, opens to nothing that counts: the call asks again and
    /// nothing is submitted.
    @Test func tokenIsBoundToItsArgumentsAndItsClient() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)

        // Act
        let otherArguments = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("b", token: token), line: 2), for: AccessWorld.peer())
        let otherClient = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 3), for: AccessWorld.peer("other", connection: 2))

        // Assert
        #expect(otherArguments.errorCode == "confirmation_required")
        #expect(otherClient.errorCode == "confirmation_required")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A token issued by one tool, presented to another tool with the same arguments, confirms nothing: the other tool
    /// asks again and nothing is submitted.
    @Test func tokenIsBoundToItsTool() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)

        // Act
        let otherTool = await server.callTool(try AccessWorld.call("confirm_probe_twin", Self.arguments("a", token: token), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(otherTool.errorCode == "confirmation_required")
        #expect(otherTool.confirmationToken != token)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A confirmation's `requestState` issued by one tool, presented with an accepting answer to another tool with the
    /// same arguments, confirms nothing: the other tool asks again with its own state and nothing is submitted.
    @Test func confirmationRequestStateIsBoundToItsTool() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let asked = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        let state = try #require(asked.requestState)
        let answer = [ConfirmProbe.prompt.key: #"{"action":"accept","content":{"confirm":true}}"#]

        // Act
        let otherTool = await server.callTool(
            try AccessWorld.call(
                "confirm_probe_twin", Self.arguments("a"), peer: AccessWorld.modernEliciting, line: 2, requestState: state, responses: answer),
            for: AccessWorld.peer())

        // Assert
        #expect(otherTool.inputRequests.map(\.key) == ["go"])
        #expect(otherTool.requestState != state)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A confirmation's `requestState` issued for one call's arguments, presented with an accepting answer on the same
    /// tool with other arguments, confirms nothing: the user's OK for one command never runs another, so the call asks
    /// again with a new state and nothing is submitted.
    @Test func confirmationRequestStateIsBoundToItsArguments() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let asked = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        let state = try #require(asked.requestState)
        let answer = [ConfirmProbe.prompt.key: #"{"action":"accept","content":{"confirm":true}}"#]

        // Act
        let otherArguments = await server.callTool(
            try AccessWorld.call(
                "confirm_probe", Self.arguments("b"), peer: AccessWorld.modernEliciting, line: 2, requestState: state, responses: answer),
            for: AccessWorld.peer())

        // Assert
        #expect(otherArguments.inputRequests.map(\.key) == ["go"])
        #expect(otherArguments.requestState != nil)
        #expect(otherArguments.requestState != state)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A token issued before an agent restart (a new start epoch) is refused: the call asks again and nothing is
    /// submitted.
    @Test func tokenFromBeforeARestartIsRefused() async throws {
        // Arrange
        let world = CommandWorld()
        let before = try Self.server(world)
        let first = await before.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)
        let restarted = try Self.server(world, confirmations: ConfirmationLedger(epoch: AgentStartEpoch(time: world.time.timeSource), time: world.time.timeSource))

        // Act
        let outcome = await restarted.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "confirmation_required")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A token five minutes old on the injected clock has expired: the call asks again and nothing is submitted.
    @Test func tokenExpiresAfterFiveMinutes() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)
        await world.time.advance(by: .seconds(300))

        // Act
        let outcome = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "confirmation_required")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// With 1,024 unexpired entries the ledger answers `full` and evicts nothing; once they expire on the clock, a new
    /// confirmation is accepted and the expired entries are gone.
    @Test func fullUsedSetRefusesWithoutEvictingAndExpiredEntriesLeave() async throws {
        // Arrange
        let time = ManualTimeSource()
        let ledger = ConfirmationLedger(epoch: AgentStartEpoch(time: time.timeSource), time: time.timeSource)
        func state(_ number: Int) async -> ConfirmationState {
            ConfirmationState(
                arguments: [], answered: [], asking: "go", expires: await ledger.expiryOfNewToken(), epoch: ledger.epoch.bytes,
                nonce: Array(String(number).utf8))
        }
        var accepted = 0
        for number in 0..<ConfirmationLedger.capacity where await ledger.accept(await state(number)) == .accepted {
            accepted += 1
        }

        // Act
        let overFull = await ledger.accept(await state(ConfirmationLedger.capacity))
        let heldWhenFull = await ledger.usedCount
        await time.advance(by: .seconds(300))
        let afterExpiry = await ledger.accept(await state(ConfirmationLedger.capacity + 1))
        let heldAfter = await ledger.usedCount

        // Assert
        #expect(accepted == 1_024)
        #expect(overFull == .full)
        #expect(heldWhenFull == 1_024)
        #expect(afterExpiry == .accepted)
        #expect(heldAfter == 1)
    }

    /// A full used set answers the call `busy` and submits nothing.
    @Test func callWithAFullUsedSetIsBusy() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), line: 1), for: AccessWorld.peer())
        let token = try #require(first.confirmationToken)
        for number in 0..<ConfirmationLedger.capacity {
            _ = await world.confirmations.accept(
                ConfirmationState(
                    arguments: [], answered: [], asking: "go", expires: await world.confirmations.expiryOfNewToken(),
                    epoch: world.confirmations.epoch.bytes, nonce: Array("fill-\(number)".utf8)))
        }

        // Act
        let outcome = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a", token: token), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "busy")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A modern request that declared form elicitation gets `input_required` with one form request; the retry with
    /// the state and an accepting answer submits once, and replaying both asks again and submits nothing more.
    @Test func modernFormConfirmationReEntersOnce() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let asked = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        let state = try #require(asked.requestState)
        let answer = [ConfirmProbe.prompt.key: #"{"action":"accept","content":{"confirm":true}}"#]

        // Act
        let confirmed = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting, line: 2, requestState: state, responses: answer),
            for: AccessWorld.peer())
        let replayed = await server.callTool(
            try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting, line: 3, requestState: state, responses: answer),
            for: AccessWorld.peer())

        // Assert
        #expect(asked.inputRequests.map(\.key) == ["go"])
        #expect(confirmed.state == "queued")
        #expect(replayed.requestState != nil)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// An answer to a confirmation's form that does not go ahead (agent access 4.7): every one must leave the command
    /// unsubmitted.
    enum RefusingAnswer: String, CaseIterable, Sendable {
        /// The user chose Don't Allow.
        case decline = #"{"action":"decline"}"#
        /// The user dismissed the form without a choice.
        case cancel = #"{"action":"cancel"}"#
        /// The user pressed OK with Confirm unticked.
        case acceptUnconfirmed = #"{"action":"accept","content":{"confirm":false}}"#
    }

    /// The eliciting request a confirmation is asked over: each era re-enters with the sealed `requestState`.
    enum ElicitingPeer: CaseIterable, Sendable {
        /// A modern request that declared form elicitation (MRTR `input_required`).
        case modern
        /// A 2025-11-25 session that declared form elicitation (the legacy adapter's `elicitation/create`).
        case legacy

        /// The request's peer.
        var request: RequestPeer {
            switch self {
            case .modern: AccessWorld.modernEliciting
            case .legacy: AccessWorld.legacyEliciting
            }
        }
    }

    /// Don't Allow, a dismissal, and OK with Confirm unticked each answer `confirmation_declined` and submit nothing,
    /// on a modern request and on a 2025-11-25 session alike.
    @Test(arguments: RefusingAnswer.allCases, ElicitingPeer.allCases)
    func declinedConfirmationSubmitsNothing(answer: RefusingAnswer, peer: ElicitingPeer) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let asked = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: peer.request), for: AccessWorld.peer())
        let state = try #require(asked.requestState)

        // Act
        let declined = await server.callTool(
            try AccessWorld.call(
                "confirm_probe", Self.arguments("a"), peer: peer.request, line: 2, requestState: state,
                responses: [ConfirmProbe.prompt.key: answer.rawValue]), for: AccessWorld.peer())

        // Assert
        #expect(asked.inputRequests.map(\.key) == ["go"])
        #expect(declined.errorCode == "confirmation_declined")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// Every form request Fabric sends asks only a boolean: no property is a string, none has a format, and no name
    /// suggests a secret, so form elicitation never asks for one.
    @Test func noFormRequestAsksForASecret() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let modern = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("a"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        let legacy = await server.callTool(try AccessWorld.call("confirm_probe", Self.arguments("b"), peer: AccessWorld.legacyEliciting), for: AccessWorld.peer())
        let schemas = (modern.inputRequests + legacy.inputRequests).compactMap { entry -> JSONValue? in
            guard case .form(_, let schema) = entry.request else {
                return nil
            }
            return schema
        }

        // Assert
        #expect(schemas.count == 2)
        for schema in schemas {
            guard case .object(let object) = schema, case .object(let properties)? = object["properties"] else {
                Issue.record("a form schema without properties")
                continue
            }
            for member in properties.members {
                guard case .object(let property) = member.value else {
                    Issue.record("a property that is not an object")
                    continue
                }
                #expect(property["type"] == "boolean")
                #expect(property["format"] == nil)
                #expect(!["password", "secret", "token", "passphrase", "key"].contains { member.key.rawValue.lowercased().contains($0) })
            }
        }
        await world.finish()
    }
}
