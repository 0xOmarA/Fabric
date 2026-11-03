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
import FabricTestTime
import FabricWork
import Testing

/// The gateway's follow-up (agent access 6.3 step 5): it waits on the account's change feed, never polling, until the
/// operation's status is final or needs the user, or until `wait_seconds` pass on the injected clock, and then answers
/// the operation's current state.
@Suite(.scratchDirectory)
struct FollowUpTests {
    /// A server with the converse probe.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.server(try AccessCatalog { ConverseProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// A call that waits answers on the commit that settles its operation, with no clock moving: the outcome the
    /// tool rebuilds from the success.
    @Test func followUpAnswersOnTheSettlingCommit() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let waiting = try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"a","wait_seconds":10}"#)

        // Act
        let call = Task {
            let outcome = await server.callTool(waiting, for: AccessWorld.peer())
            world.alice.endWaits()
            return outcome
        }
        await world.alice.submissions(atLeast: 1)
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .running(.measured(done: 1, total: 4)))
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))
        let outcome = await call.value

        // Assert
        #expect(outcome.state == "succeeded")
        #expect(outcome.value(at: "outcome", "label") == "sent")
        await world.finish()
    }

    /// A call whose operation does not settle within `wait_seconds` answers its current state once they pass on the
    /// manual clock, with its handle, and not before.
    @Test func followUpAnswersTheCurrentStateWhenWaitSecondsPass() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let waiting = try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"a","wait_seconds":3}"#)

        // Act
        let call = world.time.activity.root("test.call") {
            let outcome = await server.callTool(waiting, for: AccessWorld.peer())
            world.alice.endWaits()
            return outcome
        }
        await world.alice.subscribers(atLeast: 1)
        await world.time.settle()
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .waiting(.forNetwork))
        await world.time.settle()
        await world.time.advance(by: .seconds(3))
        let outcome = await call.value

        // Assert
        #expect(outcome.state == "waiting")
        #expect(outcome.value(at: "waiting") == "for_network")
        #expect(outcome.handle == OperationHandle(id).text)
        await world.finish()
    }

    /// A call whose operation comes to need the user answers on that commit, before `wait_seconds` pass on the manual
    /// clock: the report says it waits for the user in Fabric, so the model learns at once rather than after the wait.
    @Test func followUpAnswersOnTheCommitThatNeedsTheUser() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let waiting = try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"a","wait_seconds":10}"#)
        let answered = Arrivals()
        let call = world.time.activity.root("test.call") {
            let outcome = await server.callTool(waiting, for: AccessWorld.peer())
            answered.arrive()
            world.alice.endWaits()
            return outcome
        }
        await world.alice.subscribers(atLeast: 1)
        await world.time.settle()
        let id = try #require(world.alice.submitted.first?.id)
        let reason = NeedsUserReason(
            wait: .forYouInFabric, sentence: "Fabric needs your password to finish this.", destination: .parkedIntent(id),
            answer: .parkSheet(.interactiveAuthRequired))

        // Act
        world.alice.set(id, status: .needsUser(reason))
        await world.time.settle()
        let answeredBeforeTheWaitPassed = answered.count == 1
        await world.time.advance(by: .seconds(10))
        let outcome = await call.value

        // Assert
        #expect(answeredBeforeTheWaitPassed)
        #expect(outcome.state == "waiting")
        #expect(outcome.value(at: "needs_you_in_fabric") == true)
        await world.finish()
    }
}
