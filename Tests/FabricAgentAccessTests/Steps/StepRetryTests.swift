import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// One `client_request_id` never acts twice across a Fabric-side step (agent access 6.3, 4.7; finding B39): with "Ask
/// before messaging someone new" on, `message_person`'s first call to someone new stores a first-contact step whose
/// command is named from the step, and once the user allowed it the chat exists, so the same call again plans a send
/// with no step. That retry must join the step's operation, not send the first message a second time. The other way
/// round too: a first call that sent with no step, retried after the user turned the option on, joins its send and
/// stores no step. `first_contact_probe` plans as `message_person` does (`StepTools.swift`).
@Suite(.scratchDirectory)
struct StepRetryTests {
    /// Alice's grant under Read and Send, every class consented.
    private static let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend)
    /// The probe's arguments under one request ID.
    private static let arguments = #"{"label":"a","client_request_id":"first-contact-1","wait_seconds":0}"#

    /// A server with the first-contact probe and the framework's operation tools, the allow check reading alice's grant.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.steps.grants.grant(grant)
        let client = try #require(ApprovedClient(key: AccessWorld.client, grants: [grant], name: "Test Client", stepURLs: .refusesCustomSchemes))
        return world.server(
            try AccessCatalog.production().adding(try AccessCatalog { FirstContactProbe.self }), standings: ["approved": .approved(client)],
            facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The call stores its step; the user allows it and reading the operation submits the step's command; the same call
    /// again, now that the chat exists, answers the step's operation and submits nothing more: one command in the inbox,
    /// the step's, and one step row.
    @Test func retryAfterAnAllowedStepJoinsTheStepsOperation() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("first_contact_probe", Self.arguments, line: 1), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row.id, .allowed)
        _ = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#, line: 2), for: AccessWorld.peer())

        // Act
        let retry = try await FirstContactProbe.$chatExists.withValue(true) {
            await server.callTool(try AccessWorld.call("first_contact_probe", Self.arguments, line: 3), for: AccessWorld.peer())
        }

        // Assert
        #expect(first.state == "waiting")
        #expect(retry.handle == handle)
        #expect(retry.state == "queued")
        #expect(world.alice.submitted.map(\.id) == [row.command])
        #expect(await world.steps.store.all.count == 1)
        await world.finish()
    }

    /// The call sends with no step; the user then turns the option on, so the same call plans the step: it answers the
    /// first send's operation, stores no step and submits nothing more.
    @Test func retryThatWouldNowAskJoinsTheFirstSend() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try await FirstContactProbe.$chatExists.withValue(true) {
            await server.callTool(try AccessWorld.call("first_contact_probe", Self.arguments, line: 1), for: AccessWorld.peer())
        }

        // Act
        let retry = await server.callTool(try AccessWorld.call("first_contact_probe", Self.arguments, line: 2), for: AccessWorld.peer())

        // Assert
        #expect(first.handle != nil)
        #expect(retry.handle == first.handle)
        #expect(world.alice.submitted.count == 1)
        #expect(await world.steps.store.all.isEmpty)
        await world.finish()
    }

    /// The same request ID with other arguments after a stored step is `request_id_conflict`, never the step's
    /// operation or a new send.
    @Test func sameRequestWithOtherArgumentsAfterAStepIsAConflict() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        _ = await server.callTool(try AccessWorld.call("first_contact_probe", Self.arguments, line: 1), for: AccessWorld.peer())
        let other = #"{"label":"b","client_request_id":"first-contact-1","wait_seconds":0}"#

        // Act
        let retry = try await FirstContactProbe.$chatExists.withValue(true) {
            await server.callTool(try AccessWorld.call("first_contact_probe", other, line: 2), for: AccessWorld.peer())
        }

        // Assert
        #expect(retry.errorCode == "request_id_conflict")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }
}
