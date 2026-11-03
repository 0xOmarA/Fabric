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
import Synchronization
import Testing

/// The gateway's follow-up (agent access 6.3 step 5): it waits on the account's change feed, never polling, until the
/// operation's status is final or needs the user, or until `wait_seconds` pass on the injected clock, and then answers
/// the operation's current state. While it follows, each measured `running` status it reads becomes the call's progress
/// (7.3): only for a request that carried a progress token, strictly increasing, at most every 500 ms on the clock.
@Suite(.scratchDirectory)
struct FollowUpTests {
    /// A server with the converse probe.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.server(try AccessCatalog { ConverseProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// A modern `tools/call` of the converse probe labelled `label`, carried by line `line`, waiting up to ten seconds,
    /// with `progress` as the request's reporter (present only when it carried `_meta.progressToken`).
    private static func probeCall(label: String, line: UInt64, progress: ProgressReporter?) throws -> ToolCall {
        let document = try JSONDocument.parse(Array(#"{"plan":"acts_converse","label":"\#(label)","wait_seconds":10}"#.utf8))
        return ToolCall(
            name: "probe_converse", arguments: document.root, peer: RequestPeer(era: .modern, capabilities: .none, declaredClient: nil),
            line: LineSequence(line), inputResponses: [:], requestState: nil, progress: progress)
    }

    /// The `notifications/progress` a request with token `token` gets for `done` of `total`.
    private static func progress(_ token: String, done: Int64, total: Int64) -> JSONValue {
        [
            "jsonrpc": "2.0", "method": "notifications/progress",
            "params": ["progressToken": .string(token), "progress": .number(JSONNumber(done)), "total": .number(JSONNumber(total))],
        ]
    }

    /// A measured `running` commit of a followed command reaches the progress of the call that follows it, with no
    /// tool code: the request that carried a token gets its own operation's figures, and the measured commit of a
    /// second call's operation, whose request carried no token, sends nothing anywhere.
    @Test func measuredRunningCommitReachesOnlyItsOwnCallsProgress() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let recorder = ProgressRecorder()
        let reporting = try Self.probeCall(label: "a", line: 1, progress: recorder.reporter(token: "a"))
        let silent = try Self.probeCall(label: "b", line: 2, progress: nil)
        let first = world.time.activity.root("test.reporting") { await server.callTool(reporting, for: AccessWorld.peer()) }
        await world.alice.subscribers(atLeast: 1)
        await world.time.settle()
        let second = world.time.activity.root("test.silent") { await server.callTool(silent, for: AccessWorld.peer()) }
        await world.alice.subscribers(atLeast: 2)
        await world.time.settle()
        let reportingID = try #require(world.alice.submitted.first?.id)
        let silentID = try #require(world.alice.submitted.last?.id)
        let done = KindStatus.succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent")))

        // Act
        world.alice.set(silentID, status: .running(.measured(done: 3, total: 4)))
        await world.time.settle()
        let afterTheSilentCommit = recorder.notifications
        world.alice.set(reportingID, status: .running(.measured(done: 1, total: 4)))
        await world.time.settle()
        let afterTheReportingCommit = recorder.notifications
        world.alice.set(reportingID, status: done)
        world.alice.set(silentID, status: done)
        let outcomes = [await first.value, await second.value]
        world.alice.endWaits()

        // Assert
        #expect(reportingID != silentID)
        #expect(afterTheSilentCommit == [])
        #expect(afterTheReportingCommit == [Self.progress("a", done: 1, total: 4)])
        #expect(outcomes.map(\.state) == ["succeeded", "succeeded"])
        await world.finish()
    }

    /// The progress a follow-up sends strictly increases and comes at most every 500 ms on the clock: a measured
    /// commit inside the interval since the last notification, or one that does not move past it, sends nothing.
    @Test func followUpProgressStrictlyIncreasesAndComesAtMostEveryHalfSecond() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let recorder = ProgressRecorder()
        let reporting = try Self.probeCall(label: "a", line: 1, progress: recorder.reporter(token: "a"))
        let call = world.time.activity.root("test.call") { await server.callTool(reporting, for: AccessWorld.peer()) }
        await world.alice.subscribers(atLeast: 1)
        await world.time.settle()
        let id = try #require(world.alice.submitted.first?.id)
        let commits: [(Duration, Int64)] = [(.zero, 1), (.zero, 2), (.milliseconds(499), 3), (.milliseconds(1), 3), (.milliseconds(500), 2), (.zero, 3), (.zero, 4)]

        // Act
        for (advance, done) in commits {
            await world.time.advance(by: advance)
            world.alice.set(id, status: .running(.measured(done: done, total: 4)))
            await world.time.settle()
        }
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))
        let outcome = await call.value
        world.alice.endWaits()

        // Assert
        #expect(
            recorder.notifications == [Self.progress("a", done: 1, total: 4), Self.progress("a", done: 3, total: 4), Self.progress("a", done: 4, total: 4)])
        #expect(outcome.state == "succeeded")
        await world.finish()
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

/// Records the progress notifications a request's reporter sends, as the connection's outbound queue would carry them.
private final class ProgressRecorder: Sendable {
    /// The notifications, in order.
    private let sent = Mutex<[JSONValue]>([])

    /// A reporter for a request whose progress token is `token`.
    func reporter(token: String) -> ProgressReporter {
        ProgressReporter(token: .string(token)) { notification in
            self.record(notification)
        }
    }

    /// The notifications sent so far.
    var notifications: [JSONValue] {
        sent.withLock { $0 }
    }

    /// Keeps one notification.
    private func record(_ notification: JSONValue) {
        sent.withLock { $0.append(notification) }
    }
}
