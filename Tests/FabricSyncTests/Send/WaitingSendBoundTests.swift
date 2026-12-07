import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// The hour a send may wait for a connection (DESIGN 3.12.3, `IntentKind.connectivityBound`, `IntentBound`): a message,
/// reaction, edit or deletion made offline still goes out by itself when the network returns within an hour of the act,
/// is held once an hour of wall-clock time has passed (counted across a quit and relaunch, from the instant the store
/// keeps), and then reaches the server only through Send Now, exactly once, or never after Delete. Each test runs the
/// real send kinds on the harness's manual clocks, with the engine's network path switched by the test.
@Suite(.serialized, .scratchDirectory)
struct WaitingSendBoundTests {
    /// Offline for 59 minutes 59 seconds after the act: still waiting, not held, and sent once when the path returns.
    @Test(arguments: HeldAct.allCases)
    func anActOneSecondShortOfTheHourGoesWhenTheNetworkReturns(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        let waiting = try await harness.intent(submitted.intent)
        try await run.online()
        let reached = act.reached(harness, submitted)
        await run.stop()

        // Assert
        #expect(waiting.state == .pending)
        #expect(reached == 1)
    }

    /// Offline for one hour after the act: held (`noConnection`), and nothing reaches the server when the path returns.
    @Test(arguments: HeldAct.allCases)
    func anActThatWaitedAnHourIsHeldAndNotSentWhenTheNetworkReturns(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.intent(submitted.intent)
        try await run.online()
        await harness.time.advance(by: .seconds(600))
        try await run.settle()
        let reached = act.reached(harness, submitted)
        let after = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(held.isHeld)
        #expect(reached == 0)
        #expect(after.isHeld)
    }

    /// The app quits 30 minutes after the act and opens again 59 minutes 59 seconds after it, still offline, in the same
    /// boot: the act is not held yet, and one second later it is. The wait runs on the machine's continuous clock from the
    /// act the store marked, through the time the app was closed, not from the relaunch.
    @Test(arguments: HeldAct.allCases)
    func aQuitAndRelaunchKeepTheHour(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await act.submit(to: harness)
        let first = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(1_800))
        try await first.settle()
        await first.stop()
        await harness.time.advance(by: .seconds(1_799))

        // Act
        let second = try await PathRun.start(harness)
        let afterRelaunch = try await harness.intent(submitted.intent)
        await harness.time.advance(by: .seconds(1))
        try await second.settle()
        let atTheHour = try await harness.intent(submitted.intent)
        await second.stop()

        // Assert
        #expect(afterRelaunch.state == .pending)
        #expect(atTheHour.isHeld)
        #expect(act.reached(harness, submitted) == 0)
    }

    /// Send Now on a held act, online: it reaches the server once, and nothing sends it again afterwards.
    @Test(arguments: HeldAct.allCases)
    func sendNowSendsTheHeldActOnce(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        try await run.online()
        let beforeSendNow = act.reached(harness, submitted)

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: submitted.transaction))
        try await run.settle()
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let reached = act.reached(harness, submitted)
        await run.stop()

        // Assert
        #expect(beforeSendNow == 0)
        #expect(reached == 1)
    }

    /// Send Now on a held act while still offline gives it a new hour from the Send Now: it waits again, is not held
    /// 59 minutes 59 seconds later, and is held again at the hour.
    @Test func sendNowOfflineStartsANewHour() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: submitted.transaction))
        try await run.settle()
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        let shortOfTheHour = try await harness.intent(submitted.intent)
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let atTheHour = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(shortOfTheHour.state == .pending)
        #expect(atTheHour.isHeld)
        #expect(HeldAct.message.reached(harness, submitted) == 0)
    }

    /// Delete on a held act removes it: its outgoing row goes, and nothing reaches the server when the path returns.
    @Test(arguments: HeldAct.allCases)
    func deleteOfAHeldActSendsNothing(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: submitted.transaction))
        try await run.settle()
        try await run.online()
        let row = try await harness.outgoing(submitted.transaction)
        let intent = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(row == .noRow)
        #expect(intent.isGone)
        #expect(act.reached(harness, submitted) == 0)
    }

    /// Delete on a message still waiting offline, long before the hour: it goes, and nothing reaches the server.
    @Test func deleteOfAWaitingMessageSendsNothing() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(60))
        try await run.settle()
        let withdrawal = try await harness.read { snapshot throws(StoreFailure) -> OutgoingWithdrawal? in
            guard case .found(let header) = try IntentRecords.header(of: submitted.intent, in: snapshot) else {
                return nil
            }
            return try OutgoingWithdrawal.of(header, in: snapshot)
        }

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: submitted.transaction))
        try await run.settle()
        try await run.online()
        let row = try await harness.outgoing(submitted.transaction)
        await run.stop()

        // Assert
        #expect(withdrawal == .possible)
        #expect(row == .noRow)
        #expect(HeldAct.message.reached(harness, submitted) == 0)
    }

    /// A message held in an encrypted room: Send Now never puts it on the wire in clear. Whatever reaches the server for
    /// it is `m.room.encrypted`.
    @Test func sendNowInAnEncryptedRoomNeverSendsInClear() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let room = try RoomId("!secret:example.org")
        try await harness.join(room, state: try HeldAct.encryptedState(of: room))
        try await harness.createOlmAccount()
        let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("secret"))
        let intent = try await harness.submit(send)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.intent(intent)
        try await run.online()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: room, item: send.transaction), lane: .serial(.room(room)))
        try await run.settle()
        await harness.time.advance(by: .seconds(600))
        try await run.settle()
        let puts = harness.server.puts.filter { $0.transaction == send.transaction }
        await run.stop()

        // Assert
        #expect(held.isHeld)
        #expect(puts.allSatisfy { $0.eventType == "m.room.encrypted" })
    }

    /// A connected program's message held after an hour: the status the program reads is "held" and needs the person in
    /// Fabric (`needsUser` with the wait `held`, the park's own sentence and answer), and the program's cancel removes
    /// it: the status then reads `cancelled`, and nothing reaches the server when the path returns.
    @Test func aProgramsHeldSendReadsHeldAndItsCancelRemovesIt() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let agent = try await AgentSide.open(harness)
        let send = try SendHarness.text("from a program")
        let id = try await agent.submitSend(send, through: harness)
        _ = try await harness.importer.importPending()
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()

        // Act
        let held = try await agent.status(of: id, SendRoomEventCommand.kind)
        _ = try await agent.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction), lane: .serial(.room(SendHarness.room)), through: harness)
        _ = try await harness.importer.importPending()
        try await run.settle()
        try await run.online()
        let after = try await agent.status(of: id, SendRoomEventCommand.kind)
        await run.stop()

        // Assert
        #expect(
            held
                == .found(
                    .needsUser(
                        NeedsUserReason(
                            wait: .held,
                            sentence: "Fabric held this because there was no connection for over an hour. It goes out only if you choose Send Now in Fabric.",
                            destination: .parkedIntent(id), answer: .parkSheet(.noConnection)))))
        #expect(after == .found(.cancelled))
        #expect(harness.server.puts.isEmpty)
    }

    /// A message written while online behind one held offline: it is not held for "no connection" (it had one). It waits
    /// in the room's order, its row saying so (`behindHeld`), even past its own hour, and goes once the held one is
    /// deleted.
    @Test func aMessageMadeOnlineBehindAHeldOneGoesWhenTheHeldOneIsDeleted() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let held = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        try await run.online()
        let later = try await HeldAct.message.submit(to: harness)
        try await run.settle()
        let repository = OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none)
        let waiting = try await repository.items(in: SendHarness.room).first { $0.transaction == later.transaction }?.queue
        await harness.time.advance(by: .seconds(7_200))
        try await run.settle()
        let beforeDelete = HeldAct.message.reached(harness, later)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: held.transaction))
        try await run.settle()
        let reached = HeldAct.message.reached(harness, later)
        let after = try await harness.intent(later.intent)
        await run.stop()

        // Assert
        #expect(waiting == .behindHeld(.message))
        #expect(beforeDelete == 0)
        #expect(reached == 1)
        #expect(!after.isHeld)
        #expect(HeldAct.message.reached(harness, held) == 0)
    }

    /// A message written offline ten minutes after one that is held, the Mac still offline when its own hour passed:
    /// when the held one is deleted after the path returns, this one is held too (it waited an hour without a connection).
    @Test func aMessageThatWaitedAnHourOfflineBehindAHeldOneIsHeldToo() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let held = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(600))
        let later = try await HeldAct.message.submit(to: harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        try await run.online()

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: held.transaction))
        try await run.settle()
        let after = try await harness.intent(later.intent)
        await run.stop()

        // Assert
        #expect(after.isHeld)
        #expect(HeldAct.message.reached(harness, later) == 0)
    }

    /// A message written offline ten minutes after one that is held, the path back fifty-five minutes later (before its
    /// own hour): it waited less than an hour without a connection, so it goes once the held one is deleted, hours later.
    @Test func aMessageThatWaitedUnderAnHourOfflineBehindAHeldOneGoes() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let held = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(600))
        let later = try await HeldAct.message.submit(to: harness)
        await harness.time.advance(by: .seconds(3_300))
        try await run.settle()
        try await run.online()
        await harness.time.advance(by: .seconds(7_200))
        try await run.settle()

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: held.transaction))
        try await run.settle()
        await run.stop()

        // Assert
        #expect(HeldAct.message.reached(harness, later) == 1)
    }

    /// A reaction made offline on a message that was itself unsent, the app relaunched online two hours later: the message
    /// is held, Send Now sends it, and the reaction, now at the front, is held (it waited two hours without the app
    /// connected); its line is carried by the event the message became.
    @Test func aHeldReactionToAMessageThatWasUnsentShowsOnTheMessageItBecame() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let message = try await HeldAct.message.submit(to: harness)
        let reaction = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: ["m.relates_to": ["rel_type": "m.annotation", "key": "👍"]], kind: .reaction, target: .pending(message.transaction))
        let reactionIntent = try await harness.submit(reaction)
        await harness.time.advance(by: .seconds(7_200))
        let run = try await PathRun.start(harness, path: .satisfied)

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: message.transaction))
        try await run.settle()
        let reactionState = try await harness.intent(reactionIntent)
        let event = try await harness.read { snapshot throws(StoreFailure) -> EventId? in
            guard case .found(let record) = try OutgoingRows.record(of: message.transaction, in: snapshot), case .sent(let event) = record.phase else {
                return nil
            }
            return event
        }
        let marks = try await harness.read { snapshot throws(StoreFailure) in try OutgoingHeld.relations(in: SendHarness.room, in: snapshot) }
        await run.stop()

        // Assert
        let sent = try #require(event)
        #expect(reactionState.isHeld)
        #expect(marks[sent]?.transaction == reaction.transaction)
        #expect(marks[sent]?.kind == .reaction)
        #expect(harness.server.puts.filter { $0.transaction == reaction.transaction }.isEmpty)
    }

    /// An edit made offline echoes its content on its message's row while it waits, and none once held after the hour.
    @Test func anEditEchoesWhileItWaitsAndNotOnceHeld() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.edit.submit(to: harness)
        let run = try await PathRun.start(harness)
        let echo = { () async throws -> String? in
            let bytes = try await harness.read { snapshot throws(StoreFailure) in try OutgoingEditEcho.content(of: submitted.transaction, in: snapshot) }
            return try bytes.map { try JSONDocument.parse($0).root.member("m.new_content").member("body").string() }
        }

        // Act
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        let waiting = try await echo()
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let held = try await echo()
        await run.stop()

        // Assert
        #expect(waiting == "edited")
        #expect(held == nil)
    }

    /// A held reaction, edit or deletion makes its room's send queue read `failed`, as a held message does (the sidebar's
    /// red mark, the Dock's Not Delivered); before the hold it read `pending`, and after Delete `empty`.
    @Test(arguments: HeldAct.allCases)
    func aHeldActMakesTheRoomsSendQueueFailed(_ act: HeldAct) async throws {
        // Arrange
        let harness = try await HeldAct.harness(projections: .relationsAndSummaries)
        let submitted = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)
        let waiting = try await Self.sendQueue(harness)

        // Act
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await Self.sendQueue(harness)
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: submitted.transaction))
        try await run.settle()
        let deleted = try await Self.sendQueue(harness)
        await run.stop()

        // Assert
        #expect(waiting == .pending)
        #expect(held == .failed)
        #expect(deleted == .empty)
    }

    /// The room's send-queue state in the summary.
    static func sendQueue(_ harness: SendHarness) async throws -> SendQueueState? {
        try await harness.read { snapshot throws(StoreFailure) -> SendQueueState? in
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: SendHarness.room, in: snapshot) else {
                return nil
            }
            return summary.sendQueue
        }
    }

    /// A message made offline whose path returns at 59 minutes 58 seconds of its own wait, the wall clock set a day forward
    /// (or back) at that moment; its first send meets a transient error and its retry comes after the hour: the
    /// connection was known to work before the message had waited its hour, so it goes and is never held, whatever the wall
    /// clock read: the server sees two sends, the one that met the error and its retry. "Before the hour" is the
    /// message's wait when the connection came up, never a wall instant. One that stays offline for 61 minutes is held.
    @Test(arguments: [ConnectionCase.upAt59ClockADayOn, .upAt59ClockADayBack, .offlineTo61])
    func theConnectionBeforeTheHourIsJudgedOnTheActsOwnWait(_ connection: ConnectionCase) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        harness.server.failTransiently(1)

        // Act
        switch connection {
        case .upAt59ClockADayOn, .upAt59ClockADayBack:
            await harness.time.advance(by: .seconds(3_598))
            try await run.settle()
            harness.bound.setWall(by: connection == .upAt59ClockADayOn ? .seconds(86_400) : .seconds(-86_400))
            try await run.online()
            await harness.time.advance(by: .seconds(60))
            try await run.settle()
        case .offlineTo61:
            await harness.time.advance(by: .seconds(3_660))
            try await run.settle()
        }
        let after = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        switch connection {
        case .upAt59ClockADayOn, .upAt59ClockADayBack:
            #expect(!after.isHeld)
            #expect(HeldAct.message.reached(harness, submitted) == 2)
        case .offlineTo61:
            #expect(after.isHeld)
            #expect(HeldAct.message.reached(harness, submitted) == 0)
        }
    }

    /// The store keeps the instant of the act (`intent_bound`), on the Mac's clock as the import read it.
    @Test func theActsInstantIsKept() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        await harness.time.advance(by: .seconds(42))

        // Act
        let submitted = try await HeldAct.message.submit(to: harness)
        let kept = try await harness.read { snapshot throws(StoreFailure) in
            try snapshot.query(BoundSinceProbe.byID, submitted.intent.bytes).first
        }

        // Assert
        #expect(kept == MacClock.reference.advanced(by: .seconds(42)).milliseconds)
    }
}

/// One act a person makes in a room that waits for the network: what it is, how the test submits it and what the
/// server received of it.
enum HeldAct: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A message.
    case message
    /// A reaction to the own message `target`.
    case reaction
    /// An edit of it.
    case edit
    /// Its deletion.
    case deletion

    /// The own message the reaction, edit and deletion act on.
    static let target = try! EventId("$mine:example.org")

    /// The name in the test's arguments.
    var testDescription: String { rawValue }

    /// A harness whose room holds `target`.
    static func harness(projections: SendProjections = .relations) async throws -> SendHarness {
        let harness = try await SendHarness.make(projections: projections)
        try await harness.sync([.message(target.rawValue, from: SendHarness.me)], edges: try UnreadEdges.first())
        return harness
    }

    /// Submits the act as the window does and imports it.
    func submit(to harness: SendHarness) async throws -> SubmittedAct {
        switch self {
        case .message:
            let send = try SendHarness.text("hello")
            return SubmittedAct(transaction: send.transaction, intent: try await harness.submit(send))
        case .reaction:
            let send = try SendFailureTests.reaction(to: Self.target, key: "👍")
            return SubmittedAct(transaction: send.transaction, intent: try await harness.submit(send))
        case .edit:
            let send = SendRoomEventCommand(
                room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
                content: JSONObject(members: [
                    JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "* edited"),
                    JSONObject.Member(key: "m.new_content", value: ["msgtype": "m.text", "body": "edited"]),
                    JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.replace", "event_id": .string(Self.target.rawValue)]),
                ]), kind: .edit, target: .event(Self.target))
            return SubmittedAct(transaction: send.transaction, intent: try await harness.submit(send))
        case .deletion:
            let redact = RedactCommand(room: SendHarness.room, target: .event(Self.target), reason: .none, transaction: .generate())
            return SubmittedAct(transaction: redact.transaction, intent: try await harness.submit(redact))
        }
    }

    /// How many requests of the act the server received.
    func reached(_ harness: SendHarness, _ submitted: SubmittedAct) -> Int {
        switch self {
        case .message, .reaction, .edit: harness.server.puts.filter { $0.transaction == submitted.transaction }.count
        case .deletion: harness.server.redactions.filter { $0.transaction == submitted.transaction }.count
        }
    }

    /// The complete state of an encrypted room the account and alice joined.
    static func encryptedState(of room: RoomId) throws -> [Decoded<TimelineEvent>] {
        [
            try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(room.rawValue)", in: room),
            try RoomEvents.state("m.room.member", UnreadFixture.alice.rawValue, #"{"membership":"join"}"#, id: "$alice-\(room.rawValue)", in: room),
            try RoomEvents.state("m.room.member", UnreadFixture.me.rawValue, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", in: room),
            try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-\(room.rawValue)", in: room),
        ]
    }
}

/// An act's transaction and intent.
struct SubmittedAct: Sendable {
    /// Its transaction ID.
    let transaction: TransactionId
    /// Its intent.
    let intent: IntentID
}

/// An intent engine on a harness's store whose network path the test switches, starting offline.
struct PathRun {
    /// The engine.
    let engine: IntentEngine
    /// Its path.
    let path: SwitchedPath
    /// The server whose held requests `stop()` releases.
    let server: ScriptedSendServer

    /// Starts an engine on `time` (the harness's own clocks by default) with no network path, its bounds judged on the
    /// harness's bound clock, and returns once it has nothing left to do.
    static func start(_ harness: SendHarness, time: ManualTimeSource? = nil, path initial: PathStatus = .unsatisfied) async throws -> PathRun {
        let path = SwitchedPath(initial)
        let engine = IntentEngine(
            writer: harness.writer, readers: harness.readers, feed: harness.feed, kinds: harness.kinds, conditions: path,
            time: (time ?? harness.time).timeSource, jitter: .none, wallClock: harness.bound.clock)
        _ = try await engine.runUntilQuiescent()
        return PathRun(engine: engine, path: path, server: harness.server)
    }

    /// Returns once the engine has nothing left to do.
    func settle() async throws {
        _ = try await engine.runUntilQuiescent()
    }

    /// The path returns; returns once the engine has nothing left to do.
    func online() async throws {
        path.set(.satisfied)
        try await settle()
    }

    /// Releases the server's held requests and stops the engine.
    func stop() async {
        server.release()
        await engine.stop()
    }
}

/// The engine's path as a test switches it: every engine run gets its own event stream.
final class SwitchedPath: WorkConditions {
    /// The path.
    private let path: Mutex<PathStatus>
    /// The live streams.
    private let streams = TrackedFanOut<WorkConditionEvent>(buffering: .unbounded)

    /// A path starting at `initial`.
    init(_ initial: PathStatus) {
        path = Mutex(initial)
    }

    /// The path now.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: path.withLock { $0 }, credentials: CredentialEpoch(1))
    }

    /// A stream of the changes from now on.
    func events() -> TrackedStream<WorkConditionEvent> {
        streams.subscribe()
    }

    /// Switches the path.
    func set(_ status: PathStatus) {
        path.withLock { $0 = status }
        streams.publish(.path(status))
    }
}

extension IntentLookup<IntentHeader> {
    /// The row's state; a missing row reads `cancelled`, which no test expects of a live act.
    var state: IntentState {
        switch self {
        case .found(let header): header.state
        case .noRow: .cancelled
        }
    }

    /// Whether the row is held for want of a connection.
    var isHeld: Bool {
        guard case .found(let header) = self else {
            return false
        }
        return OutgoingHeld.isHeld(header)
    }

    /// Whether the row is gone.
    var isGone: Bool {
        if case .noRow = self { true } else { false }
    }
}

/// The kept instant of one intent's bound.
enum BoundSinceProbe: StoreQuery {
    /// By intent.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// Unix milliseconds.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT since_ms FROM intent_bound WHERE intent_id = ?" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// When the connection came back for a message waiting offline, and what the wall clock did then.
enum ConnectionCase: String, Sendable, CustomTestStringConvertible {
    /// The path returns at 59 minutes 58 seconds of the message's wait, the wall clock set a day forward then.
    case upAt59ClockADayOn
    /// The same, the wall clock set a day back.
    case upAt59ClockADayBack
    /// No path for 61 minutes.
    case offlineTo61

    /// The name in the test's arguments.
    var testDescription: String { rawValue }
}
