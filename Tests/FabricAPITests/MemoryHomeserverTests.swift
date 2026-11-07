import FabricAPI
import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `MemoryHomeserver`: requests park until something answers them, long polls end on the server clock, the request log
/// counts exactly, dead crash worlds are dropped, and answers are shaped and dated as a server with that quirk would
/// send them (docs/TESTING.md 2, "Servers").
@Suite(.scratchDirectory)
struct MemoryHomeserverTests {
    /// Twenty poll periods of server time answer exactly twenty long polls empty, each when its 30 s timeout passes, and
    /// the poller's twenty-first poll is the one parked: one poll in flight at a time, one arrival every 30 s.
    @Test func twentyPollPeriodsAnswerExactlyTwentyLongPollsEmpty() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let poll = Sync(
            since: try SyncToken("s1"), serverTimeout: .seconds(30),
            profile: .longPoll(serverTimeout: .seconds(30), attempt: 0))
        let scope = RequestScope.account(try AccountKey("0123456789abcdef0123456789abcdef"))
        let sender = server.sender(time: time.timeSource)
        let poller = time.activity.root("poller") {
            while true {
                do throws(NetworkFailure) {
                    _ = try await sender.send(poll, scope: scope, options: SendOptions(trace: .random()))
                } catch {
                    return
                }
            }
        }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        await time.advance(by: .seconds(30 * 20))

        // Assert
        let polls = server.exchanges(matching: .sync)
        #expect(polls.filter { $0.disposition == .answered(status: 200, by: .longPollTimeout) }.count == 20)
        #expect(polls.count == 21)
        #expect(polls.map(\.arrivedAt.offset) == (0...20).map { Duration.seconds(30 * $0) })
        #expect(server.parked.map(\.id) == polls.suffix(1).map(\.id))
        #expect(server.peakInFlight(matching: .sync) == 1)
        poller.cancel()
        await poller.value
    }

    /// A request nothing answers stays parked however far the server clock moves, and so does an initial `/sync`
    /// (no `since`) whatever its timeout: their tasks are parked at a tracked wait, and only the test's answer ends them.
    @Test func requestNobodyAnswersStaysParkedThroughAnHourOfServerTime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let versions = Self.versions
        let initial = ServerRequest(.get, Self.syncPath, query: [QueryItem(name: "timeout", value: "30000")])
        let reader = time.activity.root("reader") { await server.exchange(versions) }
        _ = await server.awaitRequest(Self.versionsMatch)
        let syncer = time.activity.root("syncer") { await server.exchange(initial) }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        await time.advance(by: .seconds(3600))
        let parkedAfterAnHour = server.parked.map(\.request)
        let parkedTasks = time.activity.snapshot?.parked.sorted()
        server.answer(Self.versionsMatch, with: .ok(["versions": ["v1.11"]]))
        server.answer(.sync, with: .ok(["next_batch": "s1"]))
        let read = await reader.value
        let synced = await syncer.value

        // Assert
        #expect(parkedAfterAnHour == [versions, initial])
        #expect(parkedTasks == ["reader", "syncer"])
        #expect(Self.text(of: read) == #"{"versions":["v1.11"]}"#)
        #expect(Self.text(of: synced) == #"{"next_batch":"s1"}"#)
        #expect(
            server.exchanges.map(\.disposition) == [.answered(status: 200, by: .test), .answered(status: 200, by: .test)])
    }

    /// A long poll with `since` is answered empty, `next_batch` kept at `since`, exactly when the server clock reaches
    /// its timeout: one millisecond earlier it is still parked.
    @Test func longPollIsAnsweredEmptyExactlyWhenTheServerClockReachesItsTimeout() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let poll = Self.longPoll(since: "s7", timeoutMilliseconds: 30_000)
        let client = time.activity.root("client") { await server.exchange(poll) }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        await time.advance(by: .seconds(30) - .milliseconds(1))
        let parkedBefore = server.parked.count
        await time.advance(by: .milliseconds(1))
        let reply = await client.value

        // Assert
        #expect(parkedBefore == 1)
        #expect(Self.text(of: reply) == #"{"next_batch":"s7"}"#)
        #expect(server.exchanges.map(\.disposition) == [.answered(status: 200, by: .longPollTimeout)])
        #expect(time.sleeperCount == 0)
    }

    /// A long poll with a timeout of 0 is answered empty on arrival, and under `parkUntilAnswered` a long poll stays
    /// parked past its timeout until the test answers it.
    @Test func zeroTimeoutAnswersAtOnceAndParkUntilAnsweredIgnoresTheTimeout() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let immediate = Self.longPoll(since: "s2", timeoutMilliseconds: 0)
        let held = Self.longPoll(since: "s3", timeoutMilliseconds: 30_000)

        // Act
        let first = await server.exchange(immediate)
        server.setLongPolls(.parkUntilAnswered)
        let client = time.activity.root("client") { await server.exchange(held) }
        _ = await server.awaitRequest(.sync, count: 2)
        await time.settle()
        await time.advance(by: .seconds(3600))
        let parkedAfterAnHour = server.parked.map(\.request)
        server.answer(.sync, with: .ok(["next_batch": "s4"]))
        let second = await client.value

        // Assert
        #expect(Self.text(of: first) == #"{"next_batch":"s2"}"#)
        #expect(parkedAfterAnHour == [held])
        #expect(Self.text(of: second) == #"{"next_batch":"s4"}"#)
        #expect(
            server.exchanges.map(\.disposition) == [
                .answered(status: 200, by: .longPollTimeout), .answered(status: 200, by: .test),
            ])
    }

    /// A call from a crash-world incarnation that a halt killed is dropped: not logged, not served, counted; the same
    /// incarnation's calls before its death were served.
    @Test func requestFromADeadCrashWorldIsDroppedUnlogged() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": ["v1.11"]])))
        let world = try TestScratch.newFolder(named: "world")
        let death = CrashScopeRule(name: "test.die", match: .every, action: .halt)

        // Act
        let replies = await CrashPoints.withRules([death], world: world) { _ in
            let alive = await server.exchange(Self.versions)
            _ = CrashPoint("test.die").reach()
            let dead = await server.exchange(Self.versions)
            return [alive, dead]
        }

        // Assert
        #expect(Self.text(of: replies[0]) == #"{"versions":["v1.11"]}"#)
        #expect(replies[1] == .refused(.callerDead))
        #expect(server.exchanges.count == 1)
        #expect(server.droppedCalls == 1)
    }

    /// An answer to a request whose incarnation died while it was parked is never delivered: the log records it as
    /// undeliverable and the doomed task gets a refusal, not the answer.
    @Test func answerAfterTheCallerDiedIsNeverDelivered() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let world = try TestScratch.newFolder(named: "world")
        let death = CrashScopeRule(name: "test.die", match: .every, action: .halt)

        // Act
        let reply = await CrashPoints.withRules([death], world: world) { _ in
            let client = time.activity.root("client") { await server.exchange(Self.versions) }
            _ = await server.awaitRequest(Self.versionsMatch)
            _ = CrashPoint("test.die").reach()
            server.answer(Self.versionsMatch, with: .ok(["versions": ["v1.11"]]))
            return await client.value
        }

        // Assert
        #expect(reply == .refused(.callerDead))
        #expect(server.exchanges.map(\.disposition) == [.undeliverable])
        #expect(server.droppedCalls == 0)
    }

    /// A queued outcome answers the next matching request ahead of a standing answer, which answers every later one,
    /// the requests already parked included, until it is stopped; then requests park again.
    @Test func queuedAnswersComeBeforeStandingOnesWhichAlsoAnswerParkedRequests() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let parkedEarlier = time.activity.root("earlier") { await server.exchange(Self.versions) }
        _ = await server.awaitRequest(Self.versionsMatch)
        server.enqueue(.response(.ok(["versions": ["queued"]])), for: Self.versionsMatch)

        // Act
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": ["standing"]])))
        let earlier = await parkedEarlier.value
        let queued = await server.exchange(Self.versions)
        let standing = await server.exchange(Self.versions)
        server.stopAnswering(Self.versionsMatch)
        let later = time.activity.root("later") { await server.exchange(Self.versions) }
        _ = await server.awaitRequest(Self.versionsMatch, count: 4)
        let parkedAfterStop = server.parked.count
        server.fail(Self.versionsMatch, with: .timedOut)
        let failed = await later.value

        // Assert
        #expect(Self.text(of: earlier) == #"{"versions":["standing"]}"#)
        #expect(Self.text(of: queued) == #"{"versions":["queued"]}"#)
        #expect(Self.text(of: standing) == #"{"versions":["standing"]}"#)
        #expect(parkedAfterStop == 1)
        #expect(failed == .failed(.timedOut))
        #expect(
            server.exchanges.map(\.disposition) == [
                .answered(status: 200, by: .standing), .answered(status: 200, by: .queued),
                .answered(status: 200, by: .standing), .failed(.timedOut, by: .test),
            ])
    }

    /// Parked long polls are answered first in, first out: `answer` takes the oldest, `fail` the next.
    @Test func parkedSyncsAreAnsweredOldestFirst() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.setLongPolls(.parkUntilAnswered)
        let first = time.activity.root("first") { await server.exchange(Self.longPoll(since: "a")) }
        _ = await server.awaitRequest(.sync)
        let second = time.activity.root("second") { await server.exchange(Self.longPoll(since: "b")) }
        _ = await server.awaitRequest(.sync, count: 2)

        // Act
        let answered = server.answer(.sync, with: .ok(["next_batch": "a2"]))
        let failed = server.fail(.sync, with: .connectionLost)
        let firstReply = await first.value
        let secondReply = await second.value

        // Assert
        #expect(answered?.request.queryValue("since") == "a")
        #expect(failed?.request.queryValue("since") == "b")
        #expect(Self.text(of: firstReply) == #"{"next_batch":"a2"}"#)
        #expect(secondReply == .failed(.connectionLost))
    }

    /// A stateful route answers on arrival and, in the same step, answers a parked `/sync` with what the request
    /// changed, before anything else could (the server shuts down right after); a route that passes leaves the request
    /// to the next one.
    @Test func routeAnswersOnArrivalAndAnswersAParkedSyncInTheSameStep() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.setLongPolls(.parkUntilAnswered)
        let sends = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/")
        server.addRoute(MemoryRoute("passer", serving: sends) { _, _ in .pass })
        server.addRoute(
            MemoryRoute("send", serving: sends) { request, context in
                for parked in context.parked(matching: .sync) {
                    context.answer(
                        parked.exchange, with: .response(.ok(["next_batch": "s2", "sent": .string(request.path)])))
                }
                return .answer(.response(.ok(["event_id": "$1"])))
            })
        let syncer = time.activity.root("syncer") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync)
        let send = ServerRequest(
            .put, "/_matrix/client/v3/rooms/%21r%3Ax/send/m.room.message/t1", body: .bytes(Array("{}".utf8)))

        // Act
        let sent = await server.exchange(send)
        server.shutDown()
        let synced = await syncer.value

        // Assert
        #expect(Self.text(of: sent) == #"{"event_id":"$1"}"#)
        #expect(
            Self.text(of: synced) == #"{"next_batch":"s2","sent":"/_matrix/client/v3/rooms/%21r%3Ax/send/m.room.message/t1"}"#)
        #expect(
            server.exchanges.map(\.disposition) == [
                .answered(status: 200, by: .route("send")), .answered(status: 200, by: .route("send")),
            ])
    }

    /// A stimulus from outside the request flow answers parked requests through `update`, before anything else could
    /// (the server shuts down right after).
    @Test func stimulusAnswersParkedRequestsThroughUpdate() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let syncer = time.activity.root("syncer") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        server.update { context in
            for parked in context.parked(matching: .sync) {
                context.answer(parked.exchange, with: .response(.ok(["next_batch": "s9"])))
            }
        }
        server.shutDown()
        let synced = await syncer.value

        // Assert
        #expect(Self.text(of: synced) == #"{"next_batch":"s9"}"#)
        #expect(server.exchanges.map(\.disposition) == [.answered(status: 200, by: .stimulus)])
        #expect(time.sleeperCount == 0)
    }

    /// The stimulus observer hears every stimulus the test gives the server, each before it acts (the answered and the
    /// failed long poll are still parked when it hears them), and an in-process peer's request; a request through
    /// `receive` (a member's wire) and what the server does on its own are not stimuli.
    @Test func stimulusObserverHearsEachTestStimulusBeforeItActsAndNoWireRequest() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let journal = StimulusJournal()
        server.observeStimuli { [unowned server] in
            journal.append(server.parked.count)
        }
        let versions = RequestPattern(.get, "/_matrix/client/versions")
        server.receive(Self.longPoll(since: "s1"), ticket: server.issueTicket()) { _ in }
        await time.settle()
        let afterWire = journal.parkedCounts

        // Act
        server.answer(.sync, with: .ok(["next_batch": "s2"]))
        server.receive(Self.longPoll(since: "s2"), ticket: server.issueTicket()) { _ in }
        server.fail(.sync, with: .connectionLost)
        server.answerAlways(versions, with: .response(.ok(["versions": []])))
        server.update { _ in }
        _ = await server.exchange(ServerRequest(.get, "/_matrix/client/versions"))
        server.shutDown()

        // Assert
        #expect(afterWire.isEmpty)
        #expect(journal.parkedCounts == [1, 1, 0, 0, 0, 0])
    }

    /// Cancelling the task of a parked long poll withdraws it: the caller gets a refusal, the log says withdrawn and the
    /// poll's timer is gone from the server clock.
    @Test func cancelledCallerWithdrawsItsParkedRequestAndItsTimer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let client = time.activity.root("client") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync)
        await time.settle()
        let sleepersBefore = time.sleeperCount

        // Act
        client.cancel()
        let reply = await client.value
        await time.settle()

        // Assert
        #expect(sleepersBefore == 1)
        #expect(reply == .refused(.cancelled))
        #expect(server.exchanges.map(\.disposition) == [.withdrawn])
        #expect(server.parked.isEmpty)
        #expect(time.sleeperCount == 0)
    }

    /// A crash world dies with a long poll parked and the server closes its connections, as a server sees a killed
    /// process's sockets close: the poll is logged `callerDied` at once, so a successor's poll arriving next is the only
    /// one in flight; the dead caller's task is given nothing and stays parked where it was, its poll's timer with it; and what ends the entry
    /// later (an answer, which goes undelivered, or the task's withdrawal) leaves the log as it is.
    @Test(arguments: LaterEnd.allCases)
    func parkedRequestOfADeadWorldIsClosedAtOnceAndItsLaterEndLeavesTheLog(later: LaterEnd) async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let scope = CrashScope(world: try TestScratch.newFolder(named: "world"))
        let dead = time.activity.root("dead") {
            await CrashPoints.withScope(scope) { await server.exchange(Self.longPoll(since: "s1")) }
        }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        scope.abandon()
        server.closeConnections(of: scope)
        await time.settle()
        let atTheClose = server.exchanges.map(\.disposition)
        let parkedTasks = time.activity.snapshot?.parked.sorted()
        let successor = time.activity.root("successor") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync, count: 2)
        let peak = server.peakInFlight(matching: .sync)
        switch later {
        case .answer: _ = server.answer(.sync, with: .ok(["next_batch": "s2"]))
        case .withdrawal: dead.cancel()
        }
        let deadReply = await dead.value
        let afterTheLaterEnd = server.exchanges.map(\.disposition)
        successor.cancel()
        _ = await successor.value

        // Assert
        #expect(atTheClose == [.callerDied])
        #expect(parkedTasks == ["dead", "memoryHomeserver.longPoll"])
        #expect(peak == 1)
        #expect(deadReply == later.deadReply)
        #expect(afterTheLaterEnd == [.callerDied, .parked])
    }

    /// A paced answer of 10,000 bytes at 4,096 per second, its head after 90 s of the server clock, reaches a caller
    /// that takes progress as the head at 90 s, chunks of 4,096, 4,096 and 1,808 bytes at 91, 92 and 93 s, then the
    /// answer, and is recorded as completed; the next answer of the same pattern is whole at once (`times: 1`); a
    /// paced answer withdrawn after its first chunk ends `cancelled` and is recorded as cut after 4,096 bytes. Each paced
    /// arrival settles before the clock moves: `ManualTimeSource.advance` looks for due sleepers before it moves the
    /// clocks, so a pacer that parked during the move was never woken and the cut came before its first chunk. This
    /// replaces `pacedBodyFlowsAChunkPerServerSecondAfterItsFirstByteAndAWithdrawalCutsIt`, which advanced before the
    /// cut's arrival settled and was deleted under TESTING.md rule 1 (scripts/test-verdicts.txt).
    @Test func pacedAnswerFlowsAChunkPerServerSecondFromItsHeadAndAWithdrawalAfterItsFirstChunkCutsIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let match = RequestPattern(.get, "/_matrix/client/v3/paced")
        let body: [UInt8] = Array(repeating: 0x61, count: 10_000)
        server.answerAlways(match, with: .response(ServerResponse(status: 200, body: .bytes(body, contentType: "text/plain"))))
        server.pace(match, try BodyPacing(firstByte: .seconds(90), bytesPerSecond: 4_096), times: 1)
        server.pace(RequestPattern(.get, "/_matrix/client/v3/cut"), try BodyPacing(firstByte: .zero, bytesPerSecond: 4_096), times: 1)
        server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/cut"), with: .response(ServerResponse(status: 200, body: .bytes(body, contentType: "text/plain"))))
        let parts = PacedParts()

        // Act
        server.receive(
            ServerRequest(.get, "/_matrix/client/v3/paced"), ticket: server.issueTicket(),
            progress: { parts.record("\($0) at \(time.continuous.now.offset)") }, reply: { parts.record(Self.reply($0, at: time)) })
        await time.settle()
        await time.advance(by: .seconds(100))
        server.receive(
            ServerRequest(.get, "/_matrix/client/v3/paced"), ticket: server.issueTicket(),
            progress: { parts.record("again \($0)") }, reply: { parts.record("again " + Self.reply($0, at: time)) })
        let cutTicket = server.issueTicket()
        server.receive(
            ServerRequest(.get, "/_matrix/client/v3/cut"), ticket: cutTicket, progress: { parts.record("cut \($0)") },
            reply: { parts.record("cut " + Self.reply($0, at: time)) })
        await time.settle()
        await time.advance(by: .seconds(1))
        server.withdraw(cutTicket)
        await time.settle()
        await time.advance(by: .seconds(10))

        // Assert
        #expect(
            parts.lines == [
                "head at 90.0 seconds", "bytes(4096) at 91.0 seconds", "bytes(4096) at 92.0 seconds", "bytes(1808) at 93.0 seconds",
                "answered 10000 at 93.0 seconds", "again answered 10000 at 100.0 seconds", "cut head", "cut bytes(4096)", "cut cancelled",
            ])
        #expect(server.pacedBodies.map(\.flow) == [.completed, .cut])
        #expect(server.pacedBodies.map(\.delivered) == [10_000, 4_096])
        #expect(server.pacedBodies.map(\.size) == [10_000, 10_000])
        #expect(server.pacedBodies.map(\.began) == [.zero, .seconds(100)])
        #expect(server.pacedBodies.map(\.ended) == [.seconds(93), .seconds(101)])
        #expect(server.pacedBodies.peakFlowing == 1)
        #expect(time.activity.snapshot?.running.isEmpty != false)
    }

    /// A reply as a line: the body size and the server clock of an answer, or how it ended.
    private static func reply(_ reply: ServerReply, at time: ManualTimeSource) -> String {
        switch reply {
        case .answered(let answer): "answered \(answer.body.count) at \(time.continuous.now.offset)"
        case .failed(let fault): "failed \(fault)"
        case .refused(let refusal): "\(refusal)"
        }
    }

    /// Waiting for the n-th matching request resumes on that arrival with its exchange, and at once when it already
    /// arrived.
    @Test func awaitRequestResumesOnTheNthMatchingArrival() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": []])))
        server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/other"), with: .response(.ok([:])))
        let waiter = time.activity.root("waiter") { await server.awaitRequest(Self.versionsMatch, count: 2) }
        await time.settle()
        _ = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/other"))
        _ = await server.exchange(Self.versions)
        await time.settle()

        // Act
        let pendingAfterOne = time.activity.snapshot?.parked
        _ = await server.exchange(Self.versions)
        let second = await waiter.value
        let already = await server.awaitRequest(Self.versionsMatch, count: 1)

        // Assert
        #expect(pendingAfterOne?.contains("waiter") == true)
        #expect(second == .arrived(server.exchanges[2]))
        #expect(already == .arrived(server.exchanges[1]))
    }

    /// `unsigned.age` from the server clock is the server's now at delivery minus the event's stamp; a per-event age
    /// replaces only the listed event's; a removed age leaves the rest of `unsigned` and adds none where there was none.
    @Test func ageFromTheServerClockIsTheServersNowMinusTheEventsStamp() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let stamp = MemoryHomeserver.defaultEpoch.milliseconds + 30_000
        let body: JSONValue = [
            "chunk": [
                ["event_id": "$a", "origin_server_ts": .number(JSONNumber(stamp)), "unsigned": ["age": 5, "x": 1]],
                ["event_id": "$b", "origin_server_ts": .number(JSONNumber(stamp))],
            ]
        ]
        let messages = RequestPattern(.get, "/_matrix/client/v3/rooms/r/messages")
        let context = RequestPattern(.get, "/_matrix/client/v3/rooms/r/context/e")
        server.shape(messages, .unsignedAge(.fromServerClock))
        server.shape(messages, .unsignedAge(.perEvent(["$b": .seconds(7)])))
        server.shape(context, .unsignedAge(.removed))
        await time.advance(by: .seconds(90))
        server.enqueue(.response(.ok(body)), for: messages)
        server.enqueue(.response(.ok(body)), for: context)

        // Act
        let aged = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/rooms/r/messages"))
        let unaged = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/rooms/r/context/e"))

        // Assert
        let ts = "\(stamp)"
        #expect(
            Self.text(of: aged)
                == #"{"chunk":[{"event_id":"$a","origin_server_ts":"# + ts + #","unsigned":{"age":60000,"x":1}},"#
                + #"{"event_id":"$b","origin_server_ts":"# + ts + #","unsigned":{"age":7000}}]}"#)
        #expect(
            Self.text(of: unaged)
                == #"{"chunk":[{"event_id":"$a","origin_server_ts":"# + ts + #","unsigned":{"x":1}},"#
                + #"{"event_id":"$b","origin_server_ts":"# + ts + #"}]}"#)
    }

    /// Removing a path drops what it reaches in every room, and lazy members keep only the memberships of the
    /// timeline's senders in each joined room's state.
    @Test func removingAPathAndLazyMembersTrimTheSyncBody() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let member = { (user: String) -> JSONValue in ["type": "m.room.member", "state_key": .string(user)] }
        let body: JSONValue = [
            "next_batch": "s2",
            "rooms": [
                "join": [
                    "!r": [
                        "unread_notifications": ["highlight_count": 0],
                        "state": ["events": [member("@a"), member("@b"), ["type": "m.room.name", "state_key": ""]]],
                        "timeline": ["events": [["type": "m.room.message", "sender": "@a"]]],
                    ]
                ]
            ],
        ]
        server.shape(.sync, .removing(JSONPath(.key("rooms"), .key("join"), .each, .key("unread_notifications"))))
        server.shape(.sync, .lazyMembers)
        server.enqueue(.response(.ok(body)), for: .sync)

        // Act
        let reply = await server.exchange(Self.longPoll(since: "s1", timeoutMilliseconds: 0))

        // Assert
        #expect(
            Self.text(of: reply)
                == #"{"next_batch":"s2","rooms":{"join":{"!r":{"state":{"events":[{"type":"m.room.member","state_key":"@a"},"#
                + #"{"type":"m.room.name","state_key":""}]},"timeline":{"events":[{"type":"m.room.message","sender":"@a"}]}}}}}"#)
    }

    /// `stopShaping` ends the shaping rules of its match only: the answer after it is whole, while a rule of another
    /// match still shapes its answers.
    @Test func stopShapingEndsOnlyTheRulesOfItsMatch() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let other = RequestPattern(.get, "/_matrix/client/v3/other")
        server.answerAlways(.sync, with: .response(.ok(["next_batch": "s2", "extra": 1])))
        server.answerAlways(other, with: .response(.ok(["extra": 1, "kept": 2])))
        server.shape(.sync, .removing(JSONPath(.key("extra"))))
        server.shape(other, .removing(JSONPath(.key("extra"))))
        let shaped = await server.exchange(Self.longPoll(since: "s1", timeoutMilliseconds: 0))

        // Act
        server.stopShaping(.sync)
        let whole = await server.exchange(Self.longPoll(since: "s1", timeoutMilliseconds: 0))
        let stillShaped = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/other"))

        // Assert
        #expect(Self.text(of: shaped) == #"{"next_batch":"s2"}"#)
        #expect(Self.text(of: whole) == #"{"next_batch":"s2","extra":1}"#)
        #expect(Self.text(of: stillShaped) == #"{"kept":2}"#)
    }

    /// Answers carry the server clock's `Date`, as header text and as the server instant, unless shaped without one.
    @Test func answersCarryTheServerClocksDateUnlessShapedWithout() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let bare = RequestPattern(.get, "/_matrix/client/v3/bare")
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": []])))
        server.answerAlways(bare, with: .response(.ok([:])))
        server.shape(bare, .withoutDate)
        await time.advance(by: .seconds(61))

        // Act
        let dated = await server.exchange(Self.versions)
        let undated = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/bare"))

        // Assert
        let expected = MemoryHomeserver.defaultEpoch.advanced(by: .seconds(61))
        #expect(Self.response(of: dated)?.serverDate == .known(expected))
        let dateField = ResponseHeaders.Field(name: "Date", value: "Mon, 26 Oct 2026 09:01:01 GMT")
        #expect(Self.response(of: dated)?.headers.fields.contains(dateField) == true)
        #expect(Self.response(of: undated)?.serverDate == .unknown(.notReportedByServer))
        #expect(Self.response(of: undated)?.headers.fields.map(\.name) == ["Content-Type"])
    }

    /// A `Date` shift moves the header and the server instant of the answers it shapes ahead of the server clock, the
    /// shifts of two matching rules adding up, while other answers and the server clock stay unshifted and an answer
    /// also shaped without a `Date` carries none.
    @Test func shiftedDateRunsAheadOfTheServerClockOnlyInTheShapedAnswers() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let shifted = RequestPattern(.get, "/_matrix/client/v3/shifted")
        let bare = RequestPattern(.get, "/_matrix/client/v3/bare")
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": []])))
        server.answerAlways(shifted, with: .response(.ok([:])))
        server.answerAlways(bare, with: .response(.ok([:])))
        server.shape(shifted, .shiftingDate(.seconds(600)))
        server.shape(shifted, .shiftingDate(.seconds(60)))
        server.shape(bare, .shiftingDate(.seconds(600)))
        server.shape(bare, .withoutDate)
        await time.advance(by: .seconds(1))

        // Act
        let moved = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/shifted"))
        let plain = await server.exchange(Self.versions)
        let undated = await server.exchange(ServerRequest(.get, "/_matrix/client/v3/bare"))

        // Assert
        let start = MemoryHomeserver.defaultEpoch.advanced(by: .seconds(1))
        #expect(Self.response(of: moved)?.serverDate == .known(start.advanced(by: .seconds(660))))
        #expect(Self.response(of: moved)?.headers.fields.contains(ResponseHeaders.Field(name: "Date", value: "Mon, 26 Oct 2026 09:11:01 GMT")) == true)
        #expect(Self.response(of: plain)?.serverDate == .known(start))
        #expect(Self.response(of: undated)?.serverDate == .unknown(.notReportedByServer))
        #expect(Self.response(of: undated)?.headers.fields.map(\.name) == ["Content-Type"])
        #expect(server.now == start)
    }

    /// The `Date` text is IMF-fixdate for instants across centuries, leap days and the epoch's own day.
    @Test func dateTextIsIMFFixdate() {
        // Arrange
        let instants: [Int64] = [784_111_777_000, 951_868_799_999, -2_203_891_200_000, 0]

        // Act
        let texts = instants.map { HTTPDateText.format(ServerInstant(milliseconds: $0)) }

        // Assert
        #expect(
            texts == [
                "Sun, 06 Nov 1994 08:49:37 GMT", "Tue, 29 Feb 2000 23:59:59 GMT", "Thu, 01 Mar 1900 00:00:00 GMT",
                "Thu, 01 Jan 1970 00:00:00 GMT",
            ])
    }

    /// Through its `RequestSender` the server's answers decode, stamped with the server's date, its error answers
    /// become the failures their status and body stand for, and a lost connection is a lost read but an unknown write.
    @Test func senderDecodesAnswersAndClassifiesErrorsAndFaults() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let sender = server.sender(time: time.timeSource)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let scope = RequestScope.account(account)
        let options = SendOptions(trace: .random())
        let logout = RequestPattern(.post, "/_matrix/client/v3/logout")
        server.enqueue(.response(.ok(["versions": ["v1.11"]])), for: Self.versionsMatch)
        server.enqueue(
            .response(.json(status: 429, ["errcode": "M_LIMIT_EXCEEDED", "error": "slow", "retry_after_ms": 2000])),
            for: Self.versionsMatch)
        server.enqueue(.fault(.connectionLost), for: Self.versionsMatch)
        server.enqueue(.fault(.connectionLost), for: logout)

        // Act
        let decoded = try await sender.read(GetVersions(), scope: scope, options: ReadOptions(base: options))
        let limited = await Self.failure { () async throws(NetworkFailure) in
            _ = try await sender.send(GetVersions(), scope: scope, options: options)
        }
        let lostRead = await Self.failure { () async throws(NetworkFailure) in
            _ = try await sender.send(GetVersions(), scope: scope, options: options)
        }
        let lostWrite = await Self.failure { () async throws(NetworkFailure) in
            _ = try await sender.send(Logout(), scope: scope, options: options)
        }

        // Assert
        #expect(decoded.value.versions == ["v1.11"])
        #expect(decoded.serverDate == .known(MemoryHomeserver.defaultEpoch))
        #expect(limited == .rateLimited(retryAfter: .seconds(2)))
        #expect(lostRead == .connectivity(.lostAfterSend))
        #expect(lostWrite == .outcomeUnknown(.connectionLostAfterSend))
        #expect(server.exchanges.map(\.request.caller) == Array(repeating: .account(account), count: 4))
    }

    /// Shutting the server down fails its parked requests as lost connections, ends every request wait, and later
    /// requests fail as not connected without being logged.
    @Test func shutDownFailsParkedRequestsEndsWaitsAndRefusesLaterOnes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let client = time.activity.root("client") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync)
        let waiter = time.activity.root("waiter") { await server.awaitRequest(Self.versionsMatch) }
        await time.settle()

        // Act
        server.shutDown()
        let parkedReply = await client.value
        let wait = await waiter.value
        let later = await server.exchange(Self.versions)
        await time.settle()

        // Assert
        #expect(parkedReply == .failed(.connectionLost))
        #expect(wait == .shutDown)
        #expect(later == .failed(.notConnected))
        #expect(server.exchanges.map(\.disposition) == [.failed(.connectionLost, by: .shutDown)])
        #expect(time.sleeperCount == 0)
    }

    /// Cancelling the task that waits in `awaitRequest` ends its wait as cancelled, not as a shutdown: the server still
    /// runs, and a later arrival is served and resumes nothing.
    @Test func awaitRequestCancelledWhileWaitingEndsCancelled() async {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": []])))
        let waiter = time.activity.root("waiter") { await server.awaitRequest(Self.versionsMatch) }
        await time.settle()

        // Act
        waiter.cancel()
        let wait = await waiter.value
        let later = await server.exchange(Self.versions)

        // Assert
        #expect(wait == .cancelled)
        #expect(Self.text(of: later) == #"{"versions":[]}"#)
        #expect(server.exchanges.map(\.disposition) == [.answered(status: 200, by: .standing)])
    }

    /// A task already cancelled when it calls `awaitRequest` gets `.cancelled` at once, though the server runs and
    /// nothing has arrived: its withdrawn request is the only exchange.
    @Test func awaitRequestFromAnAlreadyCancelledTaskEndsCancelled() async {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let waiter = time.activity.root("waiter") { () -> RequestWait in
            _ = await server.exchange(Self.versions)
            return await server.awaitRequest(.sync)
        }
        _ = await server.awaitRequest(Self.versionsMatch)
        await time.settle()

        // Act
        waiter.cancel()
        let wait = await waiter.value

        // Assert
        #expect(wait == .cancelled)
        #expect(server.exchanges.map(\.disposition) == [.withdrawn])
    }

    /// A `/sync` with `since` that a route parks is the route's to answer: the long-poll rule does not apply, so it
    /// stays parked an hour past its timeout with no timer on the server clock, until a stimulus answers it.
    @Test func syncThatARouteParksStaysParkedPastItsTimeout() async {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.addRoute(MemoryRoute("holder", serving: .sync) { _, _ in .park })
        let client = time.activity.root("client") { await server.exchange(Self.longPoll(since: "s1")) }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        await time.advance(by: .seconds(3600))
        let parkedAfterAnHour = server.parked.count
        let sleepersAfterAnHour = time.sleeperCount
        server.update { context in
            for parked in context.parked(matching: .sync) {
                context.answer(parked.exchange, with: .response(.ok(["next_batch": "s2"])))
            }
        }
        let reply = await client.value

        // Assert
        #expect(parkedAfterAnHour == 1)
        #expect(sleepersAfterAnHour == 0)
        #expect(Self.text(of: reply) == #"{"next_batch":"s2"}"#)
        #expect(server.exchanges.map(\.disposition) == [.answered(status: 200, by: .stimulus)])
    }

    /// A held request parks ahead of the standing answer and the routes that would answer it, with no long-poll timer:
    /// an hour of server time, a standing answer for its path, a stimulus answering every parked request a route sees
    /// and `answer` all leave it parked; `release` lets it go on as if it arrived then, so the standing answer takes it,
    /// and a held long poll gets its timer from the release. A request that arrives after the release is not held, and a
    /// hold with a predicate holds only what it accepts: with `/sync`s without `since` held, `answer` takes the long poll
    /// that arrived after the since-less one, and the since-less one only after its release.
    @Test func heldRequestStaysParkedUntilItsReleaseThenGoesOnAsIfItArrivedThen() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.hold(Self.versionsMatch)
        server.hold(.sync)
        let held = time.activity.root("held") { await server.exchange(Self.versions) }
        _ = await server.awaitRequest(Self.versionsMatch)
        let poll = time.activity.root("poll") { await server.exchange(Self.longPoll(since: "h1")) }
        _ = await server.awaitRequest(.sync)
        await time.settle()

        // Act
        await time.advance(by: .seconds(3600))
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": ["standing"]])))
        server.update { context in
            for parked in context.parked {
                context.answer(parked.exchange, with: .response(.ok(["seen": true])))
            }
        }
        let answered = server.answer(Self.versionsMatch, with: .ok(["versions": ["test"]]))
        let parkedWhileHeld = server.parked.map { $0.request.path }
        let sleepersWhileHeld = time.sleeperCount
        let releasedVersions = server.release(Self.versionsMatch)
        let reply = await held.value
        let releasedPoll = server.release(.sync)
        await time.settle()
        let sleepersAfterRelease = time.sleeperCount
        await time.advance(by: .seconds(30))
        let pollReply = await poll.value
        let later = await server.exchange(Self.versions)
        server.hold(.sync) { $0.queryValue("since") == nil }
        let initial = time.activity.root("initial") { await server.exchange(ServerRequest(.get, Self.syncPath)) }
        _ = await server.awaitRequest(.sync, count: 2)
        let polled = time.activity.root("polled") { await server.exchange(Self.longPoll(since: "h2")) }
        _ = await server.awaitRequest(.sync, count: 3)
        let answeredWhileHeld = server.answer(.sync, with: .ok(["next_batch": "p2"]))
        _ = await polled.value
        server.release(.sync)
        let answeredAfterRelease = server.answer(.sync, with: .ok(["next_batch": "i1"]))
        _ = await initial.value

        // Assert
        #expect(answered == nil)
        #expect(parkedWhileHeld == [Self.versionsPath, Self.syncPath])
        #expect(sleepersWhileHeld == 0)
        #expect(releasedVersions == 1)
        #expect(Self.text(of: reply) == #"{"versions":["standing"]}"#)
        #expect(releasedPoll == 1)
        #expect(sleepersAfterRelease == 1)
        #expect(Self.text(of: pollReply)?.contains(#""next_batch":"h1""#) == true)
        #expect(Self.text(of: later) == #"{"versions":["standing"]}"#)
        #expect(answeredWhileHeld?.request.queryValue("since") == "h2")
        #expect(answeredAfterRelease.map { $0.request.queryValue("since") == nil } == true)
        #expect(
            server.exchanges.map(\.disposition) == [
                .answered(status: 200, by: .standing), .answered(status: 200, by: .longPollTimeout), .answered(status: 200, by: .standing),
                .answered(status: 200, by: .test), .answered(status: 200, by: .test),
            ])
    }

    /// A fixed age sets the scripted `unsigned.age` on every event, replacing the age one had and adding it where there
    /// was none.
    @Test func fixedAgeSetsTheScriptedAgeOnEveryEvent() async {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let path = "/_matrix/client/v3/rooms/r/messages"
        let body: JSONValue = [
            "chunk": [
                ["event_id": "$a", "origin_server_ts": 1, "unsigned": ["age": 5]],
                ["event_id": "$b", "origin_server_ts": 2],
            ]
        ]
        server.shape(RequestPattern(.get, path), .unsignedAge(.fixed(.milliseconds(4321))))
        server.enqueue(.response(.ok(body)), for: RequestPattern(.get, path))

        // Act
        let reply = await server.exchange(ServerRequest(.get, path))

        // Assert
        #expect(
            Self.text(of: reply)
                == #"{"chunk":[{"event_id":"$a","origin_server_ts":1,"unsigned":{"age":4321}},"#
                + #"{"event_id":"$b","origin_server_ts":2,"unsigned":{"age":4321}}]}"#)
    }

    /// A path ending in `each` removes every member of the object and every element of the array it reaches, keeping
    /// the emptied container and its siblings.
    @Test func pathEndingInEachEmptiesTheObjectOrArrayItReaches() async {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let path = "/_matrix/client/v3/thing"
        let body: JSONValue = ["map": ["x": 1, "y": 2], "list": [1, 2, 3], "kept": "k"]
        server.shape(RequestPattern(.get, path), .removing(JSONPath(.key("map"), .each)))
        server.shape(RequestPattern(.get, path), .removing(JSONPath(.key("list"), .each)))
        server.enqueue(.response(.ok(body)), for: RequestPattern(.get, path))

        // Act
        let reply = await server.exchange(ServerRequest(.get, path))

        // Assert
        #expect(Self.text(of: reply) == #"{"map":{},"list":[],"kept":"k"}"#)
    }

    /// Setting a path adds its last key to every joined room that lacks it and replaces it in a room that has it, and
    /// leaves a body the path does not reach as it was.
    @Test func settingAPathAddsOrReplacesWhatItReachesInEveryRoom() async {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let counts: JSONValue = ["notification_count": 99, "highlight_count": 42]
        let body: JSONValue = [
            "next_batch": "s2",
            "rooms": ["join": ["!a": ["unread_notifications": ["notification_count": 1]], "!b": ["timeline": ["events": []]]]],
        ]
        server.shape(.sync, .setting(JSONPath(.key("rooms"), .key("join"), .each, .key("unread_notifications")), counts))
        server.enqueue(.response(.ok(body)), for: .sync)
        server.enqueue(.response(.ok(["next_batch": "s3"])), for: .sync)

        // Act
        let rooms = await server.exchange(Self.longPoll(since: "s1", timeoutMilliseconds: 0))
        let none = await server.exchange(Self.longPoll(since: "s2", timeoutMilliseconds: 0))

        // Assert
        #expect(
            Self.text(of: rooms)
                == #"{"next_batch":"s2","rooms":{"join":{"!a":{"unread_notifications":{"notification_count":99,"highlight_count":42}},"#
                + #""!b":{"timeline":{"events":[]},"unread_notifications":{"notification_count":99,"highlight_count":42}}}}}"#)
        #expect(Self.text(of: none) == #"{"next_batch":"s3"}"#)
    }

    /// The sender stamps `receivedAt` on the caller's clock, not the server's: a component on its own source finds its
    /// receipt exactly where its clock stands, while the server clock dates the answer.
    @Test func senderStampsReceiptsOnTheCallersClock() async throws {
        // Arrange
        let serverTime = ManualTimeSource()
        let client = ManualTimeSource()
        let server = MemoryHomeserver(time: serverTime)
        let sender = server.sender(time: client.timeSource)
        let start = client.timeSource.continuousNow
        let scope = RequestScope.account(try AccountKey("0123456789abcdef0123456789abcdef"))
        server.answerAlways(Self.versionsMatch, with: .response(.ok(["versions": ["v1.11"]])))
        await serverTime.advance(by: .seconds(61))
        await client.advance(by: .seconds(5))

        // Act
        let received = try await sender.send(GetVersions(), scope: scope, options: SendOptions(trace: .random()))

        // Assert
        #expect(received.receivedAt == start.advanced(by: .seconds(5)))
        #expect(received.serverDate == .known(MemoryHomeserver.defaultEpoch.advanced(by: .seconds(61))))
    }

    // MARK: Support

    /// The versions path.
    private static let versionsPath = "/_matrix/client/versions"
    /// The sync path.
    private static let syncPath = "/_matrix/client/v3/sync"
    /// A versions request.
    private static let versions = ServerRequest(.get, versionsPath)
    /// The versions requests.
    private static let versionsMatch = RequestPattern(.get, versionsPath)

    /// A `/sync` from `since` with a timeout.
    private static func longPoll(since: String, timeoutMilliseconds: Int = 30_000) -> ServerRequest {
        ServerRequest(
            .get, syncPath,
            query: [QueryItem(name: "since", value: since), QueryItem(name: "timeout", value: "\(timeoutMilliseconds)")])
    }

    /// The delivered response of a reply, absent for a failure or refusal.
    private static func response(of reply: ServerReply) -> DeliveredAnswer? {
        guard case .answered(let response) = reply else {
            return nil
        }
        return response
    }

    /// The body text of an answered reply.
    private static func text(of reply: ServerReply) -> String? {
        response(of: reply).map { String(decoding: $0.body, as: UTF8.self) }
    }

    /// The failure `body` throws; absent when it returns.
    private static func failure(_ body: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do throws(NetworkFailure) {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}

/// What a server's stimulus observer heard: the parked requests at each stimulus, in order.
private final class StimulusJournal: Sendable {
    /// The counts.
    private let counts = Mutex<[Int]>([])

    /// An empty journal.
    init() {}

    /// Records one stimulus with `parked` requests parked.
    func append(_ parked: Int) {
        counts.withLock { $0.append(parked) }
    }

    /// The parked counts heard so far.
    var parkedCounts: [Int] {
        counts.withLock { $0 }
    }
}

/// What ends a dead caller's parked request after the server closed its connections.
enum LaterEnd: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The test answers it.
    case answer
    /// The dead caller's task is cancelled and withdraws it.
    case withdrawal

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// What the dead caller's task is given: a refusal either way, never the answer.
    var deadReply: ServerReply {
        switch self {
        case .answer: .refused(.callerDead)
        case .withdrawal: .refused(.cancelled)
        }
    }
}

/// The lines a paced exchange's callbacks wrote, in order.
private final class PacedParts: Sendable {
    /// The lines.
    private let state = Mutex<[String]>([])

    /// Appends `line`.
    func record(_ line: String) {
        state.withLock { $0.append(line) }
    }

    /// The lines so far.
    var lines: [String] {
        state.withLock { $0 }
    }
}
