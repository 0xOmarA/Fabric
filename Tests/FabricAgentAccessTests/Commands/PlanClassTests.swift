import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The gateway checks the payload, not the tool (agent access 4.2 rules 1 to 3 and 6, AA-T10's class legs): a plan's
/// payload must act in one of the tool's classes, admitted without a step and consented to; a class that needs a step
/// and a `.cancellation` value are refused in any plan; a query's raised and local submissions pass the same check
/// against their own rule. Every refusal is `internal_fault` with nothing indexed or submitted.
@Suite(.scratchDirectory)
struct PlanClassTests {
    /// A server for alice under Read and Send, every class consented, with every probe tool.
    private static func server(_ world: CommandWorld, standing: ClientStanding = AccessWorld.sender) throws -> AccessServer {
        world.server(
            try AccessCatalog {
                ConverseProbe.self
                MembershipProbe.self
                RoomSettingsProbe.self
                ModerationProbe.self
                SecurityProbe.self
                AccountProbe.self
                ProbeReader.self
            }, standings: ["approved": standing], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The arguments of a probe call planning `plan`.
    private static func plan(_ plan: String) -> String {
        #"{"plan":"\#(plan)","label":"a","wait_seconds":0}"#
    }

    /// A payload of each class the admission table marks `admittedWithFabricStep` (`moderation`, `security`,
    /// `account`), in a plan that is not a step plan, is refused before anything is stored or submitted, whether the
    /// tool declared that class or `converse`.
    @Test(arguments: [
        ["probe_moderation", "acts_moderation"], ["probe_security", "acts_security"], ["probe_account", "acts_account"],
        ["probe_converse", "acts_moderation"], ["probe_converse", "acts_security"], ["probe_converse", "acts_account"],
    ])
    func stepClassPayloadOutsideAStepPlanIsRefusedBeforeAnythingIsStored(call: [String]) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call(call[0], Self.plan(call[1])), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "internal_fault")
        #expect(world.trace.entries(startingWith: "index").isEmpty)
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// A `membership` plan preparing a kick, a `converse` plan preparing a redaction of another person's message (and
    /// of one the store does not hold, whose sender counts as someone else) and a `roomSettings` plan preparing a
    /// power-levels change are each `internal_fault` with nothing stored.
    @Test(arguments: [["probe_membership", "kick"], ["probe_converse", "redact_other"], ["probe_converse", "redact_unknown"], ["probe_room_settings", "power_levels"]])
    func misclassedPlanIsAnInternalFaultWithNothingStored(call: [String]) async throws {
        // Arrange
        let world = CommandWorld()
        world.alice.setSender(AccessWorld.alice, of: ProbeEvents.own)
        world.alice.setSender(AccessWorld.bob, of: ProbeEvents.other)
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call(call[0], Self.plan(call[1])), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "internal_fault")
        #expect(world.trace.entries(startingWith: "index").isEmpty)
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// The plans whose payloads act in the tool's own class reach the inbox: a join from a `membership` tool, a rename
    /// from a `roomSettings` tool, a redaction of the user's own message (one store read of its sender) and a direct
    /// chat that creates and invites from a `converse` tool.
    @Test(arguments: [
        ["probe_membership", "join", "sync.membership"], ["probe_room_settings", "rename", "sync.setState"],
        ["probe_converse", "redact_own", "test.probe"], ["probe_converse", "open_direct_chat", "sync.openDM"],
    ])
    func planInTheToolsOwnClassReachesTheInbox(call: [String]) async throws {
        // Arrange
        let world = CommandWorld()
        world.alice.setSender(AccessWorld.alice, of: ProbeEvents.own)
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call(call[0], Self.plan(call[1])), for: AccessWorld.peer())

        // Assert
        #expect(outcome.state == "queued")
        #expect(world.alice.submitted.map(\.kind.rawValue) == [call[2]])
        await world.finish()
    }

    /// A payload of a class the grant has not consented to is refused: a `converse` tool planning a membership change
    /// under a grant that consented to `read` and `converse` only, with nothing stored. The refusal comes from the
    /// tool-class check: a grant that has not consented to a class never holds a tool listing that class, so the
    /// payload's unconsented class is always one its tool does not declare.
    @Test func classTheGrantHasNotConsentedToIsRefused() async throws {
        // Arrange
        let world = CommandWorld()
        let grant = AccessGrant(
            client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend, consentedClasses: [.read, .converse],
            generation: 1)
        let server = try Self.server(world, standing: AccessWorld.approved([grant]))

        // Act
        let outcome = await server.callTool(try AccessWorld.call("probe_converse", Self.plan("acts_membership")), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "internal_fault")
        #expect(world.trace.entries(startingWith: "index").isEmpty)
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// A `converse` tool's plan whose payload acts in `membership` or `roomSettings` is refused although the grant
    /// consented to that class and Read and Send admits it without a step: only the tool's own classes count, so the
    /// call is `internal_fault` with nothing indexed or submitted.
    @Test(arguments: ["acts_membership", "acts_room_settings"])
    func planOutsideItsToolsClassesIsRefusedThoughTheGrantConsentedToIt(plan: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("probe_converse", Self.plan(plan)), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "internal_fault")
        #expect(world.trace.entries(startingWith: "index").isEmpty)
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// `.alreadyDone` from a `moderation`, `security` or `account` tool needs no step and submits nothing: a
    /// `succeeded` report with `already_done: true` and no handle.
    @Test(arguments: ["probe_moderation", "probe_security", "probe_account"])
    func alreadyDoneNeedsNoStepAndSubmitsNothing(tool: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call(tool, Self.plan("already_done")), for: AccessWorld.peer())

        // Assert
        #expect(outcome.state == "succeeded")
        #expect(outcome.value(at: "already_done") == true)
        #expect(outcome.handle == nil)
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// A `.cancellation` value in a plan is refused: only the cancel route may submit one.
    @Test func cancellationValueInAPlanIsRefused() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("probe_converse", Self.plan("cancellation")), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "internal_fault")
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// A raised submission must act in exactly its raising rule's class: a `membership` value under a `converse` rule
    /// is refused with nothing submitted, a `converse` value is submitted.
    @Test func raisedSubmissionOfAnotherClassIsRefused() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let other = try AccessWorld.call("probe_reader", #"{"mark":true,"submit":"raised_membership"}"#)
        let own = try AccessWorld.call("probe_reader", #"{"mark":true,"submit":"raised_converse"}"#)

        // Act
        let refused = await server.callTool(other, for: AccessWorld.peer())
        let submittedBeforeOwn = world.alice.submitted.count
        let accepted = await server.callTool(own, for: AccessWorld.peer())

        // Assert
        #expect(refused.errorCode == "internal_fault")
        #expect(submittedBeforeOwn == 0)
        #expect(accepted.value(at: "raised") == true)
        #expect(world.alice.submitted.map(\.kind.rawValue) == ["test.probe"])
        await world.finish()
    }

    /// The local route takes only a kind registered `.localOnly` whose value resolves to `read`: a local `converse`
    /// value and a value of a kind any context may submit are refused with nothing submitted; a local read is
    /// submitted, with the call's origin.
    @Test func localValueMustBeALocalOnlyRead() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let converse = await server.callTool(try AccessWorld.call("probe_reader", #"{"submit":"local_converse"}"#), for: AccessWorld.peer())
        let anyContext = await server.callTool(try AccessWorld.call("probe_reader", #"{"submit":"local_any_context"}"#), for: AccessWorld.peer())
        let submittedBeforeRead = world.alice.submitted.count
        let read = await server.callTool(try AccessWorld.call("probe_reader", #"{"submit":"local_read"}"#), for: AccessWorld.peer())

        // Assert
        #expect(converse.errorCode == "internal_fault")
        #expect(anyContext.errorCode == "internal_fault")
        #expect(submittedBeforeRead == 0)
        #expect(read.value(at: "raised") == false)
        #expect(world.alice.submitted.map(\.kind.rawValue) == ["test.localProbe"])
        await world.finish()
    }
}
