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

/// `CommandGateway`'s naming of commands (agent access 6.3): a `client_request_id` names one request, bound to the
/// client, account and tool, and joins a retry only when the argument digest matches; a call without one is named by
/// the line that carried it; the digest leaves the framework arguments out.
@Suite(.scratchDirectory)
struct CommandGatewayTests {
    /// A server for alice under Read and Send with the probe tools.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.server(
            try AccessCatalog {
                ConverseProbe.self
                MembershipProbe.self
            }, standings: ["approved": AccessWorld.approved([
                AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend),
                AccessWorld.grant(AccessWorld.aliceWork, key: AccessWorld.aliceWorkKey, scope: .readAndSend),
            ])], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// A retry with the same `client_request_id` and the same arguments joins the first operation, whatever its
    /// `wait_seconds`: one command reaches the inbox, both answers carry its handle, and the retry reports the status
    /// the commit made since.
    @Test func retryWithTheSameRequestIdAndArgumentsJoinsTheFirstOperation() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"msg-1","wait_seconds":0}"#)
        let retry = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"msg-1","wait_seconds":7}"#,
            line: 2)

        // Act
        let original = await server.callTool(first, for: AccessWorld.peer())
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))
        let joined = await server.callTool(retry, for: AccessWorld.peer())

        // Assert
        #expect(world.alice.submitted.count == 1)
        #expect(original.state == "queued")
        #expect(joined.handle == original.handle)
        #expect(joined.state == "succeeded")
        #expect(joined.value(at: "outcome", "label") == "sent")
        await world.finish()
    }

    /// The same `client_request_id` with other arguments is `request_id_conflict`, refused before anything is
    /// submitted, so a second, different request is never reported as the first one's success.
    @Test func requestIdReusedWithOtherArgumentsIsAConflict() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#)
        let other = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"b","client_request_id":"1","wait_seconds":0}"#)

        // Act
        _ = await server.callTool(first, for: AccessWorld.peer())
        let conflict = await server.callTool(other, for: AccessWorld.peer())

        // Assert
        #expect(conflict.errorCode == "request_id_conflict")
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// Two calls that race on one `client_request_id` with other arguments: the second reads the name as unknown, the
    /// first's command commits before the second submits, and the inbox answers the second `alreadyPresent`. The second
    /// is still `request_id_conflict`, never answered with the first's handle as its own success.
    @Test func raceOnOneRequestIdWithOtherArgumentsIsAConflict() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#)
        let other = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"b","client_request_id":"1","wait_seconds":0}"#,
            line: 2)
        _ = await server.callTool(first, for: AccessWorld.peer())
        world.alice.hideLookups(1)

        // Act
        let raced = await server.callTool(other, for: AccessWorld.peer())

        // Assert
        #expect(raced.errorCode == "request_id_conflict")
        #expect(raced.handle == nil)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// Two calls that race on one `client_request_id` with the same arguments are one request: the second, answered
    /// `alreadyPresent` by the inbox, joins the first's operation.
    @Test func raceOnOneRequestIdWithTheSameArgumentsJoinsTheFirstOperation() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let arguments = #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#
        let original = await server.callTool(try AccessWorld.call("probe_converse", arguments), for: AccessWorld.peer())
        world.alice.hideLookups(1)

        // Act
        let raced = await server.callTool(try AccessWorld.call("probe_converse", arguments, line: 2), for: AccessWorld.peer())

        // Assert
        #expect(raced.errorCode == nil)
        #expect(raced.handle == original.handle)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// A raced name whose record committed data does not show yet (the inbox holds it, the reads do not) cannot be
    /// checked against the call's arguments, so the call is `busy`, never answered as the other call's operation.
    @Test func raceWhoseRecordIsNotReadableYetIsBusy() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#)
        let other = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"b","client_request_id":"1","wait_seconds":0}"#,
            line: 2)
        _ = await server.callTool(first, for: AccessWorld.peer())
        world.alice.hideLookups(2)

        // Act
        let raced = await server.callTool(other, for: AccessWorld.peer())

        // Assert
        #expect(raced.errorCode == "busy")
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// Two clients that reuse one `client_request_id` with the same arguments on one account and tool name two
    /// commands: the name is bound to the client, so neither joins nor conflicts with the other's.
    @Test func requestIdReusedByAnotherClientNamesAnotherCommand() async throws {
        // Arrange
        let world = CommandWorld()
        let otherClient = ClientKey(sha256Digest: Array(repeating: 9, count: 32))
        let other = AccessGrant(
            client: otherClient, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend,
            consentedClasses: Set(ActionClass.allCases), generation: 1)
        let server = world.server(
            try AccessCatalog { ConverseProbe.self },
            standings: [
                "approved": AccessWorld.sender,
                "other": ApprovedClient(key: otherClient, grants: [other], name: "Test Client").map(ClientStanding.approved) ?? .notApproved(otherClient),
            ], facts: FixedFacts(accounts: [:], rooms: [:]))
        let arguments = #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#

        // Act
        let mine = await server.callTool(try AccessWorld.call("probe_converse", arguments), for: AccessWorld.peer())
        let theirs = await server.callTool(try AccessWorld.call("probe_converse", arguments), for: AccessWorld.peer("other", connection: 2))

        // Assert
        #expect(mine.handle != nil)
        #expect(theirs.handle != nil)
        #expect(theirs.handle != mine.handle)
        #expect(world.alice.submitted.count == 2)
        await world.finish()
    }

    /// A call without a `client_request_id` is named by the bridge's identity and its line: the same line again (a
    /// replay after a reconnect) joins its operation, and another line with the same arguments is a new one.
    @Test func callWithoutARequestIdIsNamedByItsLine() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let arguments = #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","wait_seconds":0}"#

        // Act
        let first = await server.callTool(try AccessWorld.call("probe_converse", arguments, line: 4), for: AccessWorld.peer())
        let replayed = await server.callTool(try AccessWorld.call("probe_converse", arguments, line: 4), for: AccessWorld.peer())
        let next = await server.callTool(try AccessWorld.call("probe_converse", arguments, line: 5), for: AccessWorld.peer())

        // Assert
        #expect(first.handle != nil)
        #expect(replayed.handle == first.handle)
        #expect(next.handle != first.handle)
        #expect(world.alice.submitted.count == 2)
        await world.finish()
    }

    /// One `client_request_id` names a different command on another tool and on another account, so a model that
    /// reuses `1` everywhere never joins an unrelated operation.
    @Test func requestIdNamesOneCommandPerToolAndAccount() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let converse = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#)
        let membership = try AccessWorld.call(
            "probe_membership", #"{"account":"@alice:example.org","plan":"acts_membership","label":"a","client_request_id":"1","wait_seconds":0}"#)
        let work = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:work.example.org","plan":"acts_converse","label":"a","client_request_id":"1","wait_seconds":0}"#)

        // Act
        let handles = [
            await server.callTool(converse, for: AccessWorld.peer()).handle, await server.callTool(membership, for: AccessWorld.peer()).handle,
            await server.callTool(work, for: AccessWorld.peer()).handle,
        ]

        // Assert
        #expect(handles.allSatisfy { $0 != nil })
        #expect(Set(handles).count == 3)
        #expect(world.alice.submitted.count == 2)
        #expect(world.aliceWork.submitted.count == 1)
        await world.finish()
    }

    /// The command carries the `.agentAccess` origin with the calling client, the tool's name and the digest of the
    /// decoded input, and the index names its tool and account; the digest is the same for the same input whatever
    /// the framework arguments.
    @Test func commandCarriesItsOriginAndItsIndexRow() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"x","wait_seconds":0}"#)
        let second = try AccessWorld.call("probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","wait_seconds":0}"#)

        // Act
        _ = await server.callTool(first, for: AccessWorld.peer())
        _ = await server.callTool(second, for: AccessWorld.peer())
        let commands = world.alice.submitted
        let firstID = try #require(commands.first?.id)
        let entry = try await world.index.entry(of: firstID)

        // Assert
        let origins = commands.compactMap { command -> AgentAccessOrigin? in
            guard case .agentAccess(let origin) = command.origin else {
                return nil
            }
            return origin
        }
        #expect(origins.count == 2)
        #expect(origins.allSatisfy { $0.client == AccessWorld.client && $0.tool.rawValue == "probe_converse" })
        #expect(origins.first?.arguments == origins.last?.arguments)
        #expect(entry?.account == AccessWorld.aliceKey)
        #expect(entry?.tool.rawValue == "probe_converse")
        await world.finish()
    }
}
