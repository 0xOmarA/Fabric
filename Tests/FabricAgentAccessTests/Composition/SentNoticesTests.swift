import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// `fab1.a.sent` (agent access 2.7, 4.2 "Notify me when it sends"): a message an approved client sent posts "Claude
/// Code sent a message in Design" once it reaches the server, at most once per client and conversation per 10 minutes
/// on the injected clock; a send still running waits for the next change, a failed one and a silent grant post nothing,
/// and an account no longer granted drops its pending sends. A send nothing names stays while its submission runs, also
/// when the submission returns while that read is suspended, and is dropped once it returned. `SendNoticingOperations`
/// registers an agent's message sends (a direct chat's creation with its first message among them) before submitting
/// them and marks them submitted after, and nothing else.
struct SentNoticesTests {
    /// The account.
    private static let account = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    /// The client.
    private static let client = try! ClientKey(bytes: Array(repeating: 7, count: 16))
    /// The conversation "Design".
    private static let design = try! RoomId("!design:example.org")
    /// The conversation "Ops".
    private static let ops = try! RoomId("!ops:example.org")
    /// Design as the store names it.
    private static let designRoom = SentRoom(nid: try! RoomNid(4), name: UserText("Design"))
    /// Ops as the store names it.
    private static let opsRoom = SentRoom(nid: try! RoomNid(5), name: UserText("Ops"))

    /// Two sends in Design within 10 minutes post one notice, a send in Ops posts its own, and a send in Design 10
    /// minutes after the first posts again.
    @Test func sentMessagesAreNoticedOncePerClientAndConversationPerTenMinutes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let notices = RecordedNotices()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: notices)
        let first = CommandID.random()
        let second = CommandID.random()
        let other = CommandID.random()
        let later = CommandID.random()
        await sent.follow([Self.account])
        await time.settle()

        // Act
        await sent.registered(first, client: Self.client, on: Self.account)
        sends.set(first, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        await sent.registered(second, client: Self.client, on: Self.account)
        await sent.registered(other, client: Self.client, on: Self.account)
        await time.advance(by: .seconds(599))
        sends.set(second, .sent(Self.designRoom), on: Self.account)
        sends.set(other, .sent(Self.opsRoom), on: Self.account)
        await time.settle()
        await time.advance(by: .seconds(1))
        await sent.registered(later, client: Self.client, on: Self.account)
        sends.set(later, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        let left = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(
            notices.posted == [
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(4), roomName: UserText("Design"))),
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(5), roomName: UserText("Ops"))),
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(4), roomName: UserText("Design"))),
            ])
        #expect(left == 0)
    }

    /// A send still running posts nothing until a later change reads it sent; a failed send is dropped without a notice.
    @Test func runningSendWaitsForTheNextChangeAndAFailedOneIsDropped() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let notices = RecordedNotices()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: notices)
        let running = CommandID.random()
        let failing = CommandID.random()
        await sent.follow([Self.account])
        await time.settle()

        // Act
        await sent.registered(running, client: Self.client, on: Self.account)
        await sent.registered(failing, client: Self.client, on: Self.account)
        sends.set(running, .pending, on: Self.account)
        sends.set(failing, .ended, on: Self.account)
        await time.settle()
        let whileRunning = notices.posted
        let pendingWhileRunning = await sent.pendingCount(on: Self.account)
        sends.set(running, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        let pendingAfter = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(whileRunning.isEmpty)
        #expect(pendingWhileRunning == 1)
        #expect(
            notices.posted == [
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(4), roomName: UserText("Design")))
            ])
        #expect(pendingAfter == 0)
    }

    /// A send the watch reads before its inbox row exists (nothing names it) stays pending, and posts once it was
    /// submitted and the server accepted it; a send nothing names after its submission returned is dropped.
    @Test func sendNamedNowhereStaysWhileItIsSubmittedAndIsDroppedOnceItWas() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let notices = RecordedNotices()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: notices)
        let early = CommandID.random()
        let gone = CommandID.random()
        await sent.follow([Self.account])
        await time.settle()

        // Act
        await sent.registered(early, client: Self.client, on: Self.account)
        sends.set(early, .unknown, on: Self.account)
        await time.settle()
        let pendingBeforeTheInbox = await sent.pendingCount(on: Self.account)
        await sent.submitted(early, on: Self.account)
        sends.set(early, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        await sent.registered(gone, client: Self.client, on: Self.account)
        await sent.submitted(gone, on: Self.account)
        sends.set(gone, .unknown, on: Self.account)
        await time.settle()
        let pendingAfterGone = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(pendingBeforeTheInbox == 1)
        #expect(
            notices.posted == [
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(4), roomName: UserText("Design")))
            ])
        #expect(pendingAfterGone == 0)
    }

    /// A read that finds the send named nowhere while its submission runs, and is still suspended when the submission
    /// returns, keeps the send: it decides with the phase the send had before the read began, so the next change reads it
    /// sent and posts its notice.
    @Test func submissionReturningDuringAReadThatFoundTheSendNowhereKeepsIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let reads = ClockFreeLatch()
        let sends = SendStatuses(gate: reads)
        let notices = RecordedNotices()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: notices)
        let command = CommandID.random()
        await sent.follow([Self.account])
        await time.settle()

        // Act
        await sent.registered(command, client: Self.client, on: Self.account)
        sends.set(command, .unknown, on: Self.account)
        await reads.untilHeld(atLeast: 1)
        await sent.submitted(command, on: Self.account)
        reads.open()
        await time.settle()
        let pendingAfterTheRead = await sent.pendingCount(on: Self.account)
        sends.set(command, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        let pendingAfterSent = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(reads.arrivalCount == 2)
        #expect(pendingAfterTheRead == 1)
        #expect(
            notices.posted == [
                .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(4), roomName: UserText("Design")))
            ])
        #expect(pendingAfterSent == 0)
    }

    /// A grant with "Notify me when it sends" off posts nothing for a send that succeeded, and an account that is no
    /// longer granted drops its pending sends.
    @Test func silentGrantsAndUngrantedAccountsPostNothing() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let notices = RecordedNotices()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .silent), notices: notices)
        let quiet = CommandID.random()
        let dropped = CommandID.random()
        await sent.follow([Self.account])
        await time.settle()

        // Act
        await sent.registered(quiet, client: Self.client, on: Self.account)
        sends.set(quiet, .sent(Self.designRoom), on: Self.account)
        await time.settle()
        await sent.registered(dropped, client: Self.client, on: Self.account)
        await sent.follow([])
        let pendingAfterUngrant = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(notices.posted.isEmpty)
        #expect(pendingAfterUngrant == 0)
    }

    /// The gateway's command side registers an agent's message send before submitting it and withdraws it when the
    /// submission fails: a message event, a direct chat created with its first message (`message_person` to someone new)
    /// and a join that carries one (`message_person` accepting the person's invitation); a reaction, a user's message, a
    /// direct chat opened with no message, a membership change with none and another kind are not registered.
    @Test func noticingOperationsRegisterOnlyAgentMessageSends() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: RecordedNotices())
        let memory = MemoryOperations(trace: StepTrace())
        let failing = MemoryOperations(trace: StepTrace())
        failing.failSubmissions(with: .sealingKeyUnavailable(.locked))
        let other = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let source = SendNoticingOperations(base: MemoryOperationsSource(accounts: [Self.account: memory, other: failing]), sends: sent)
        let origin = CommandOrigin.agentAccess(
            AgentAccessOrigin(client: Self.client, tool: try CommandTag("send_message"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32))))
        let message = try Self.send("m.room.message", origin: origin)
        let reaction = try Self.send("m.reaction", origin: origin)
        let users = try Self.send("m.room.message", origin: .ui)
        let membership = try Command(MembershipCommand(room: Self.design, action: .leave), lane: .serial(.room(Self.design)), origin: origin)
        let refused = try Self.send("m.room.message", origin: origin)
        let carol = try UserId("@carol:example.org")
        let created = try Command(
            OpenDMCommand(user: carol, firstMessage: FirstMessage(content: ["msgtype": "m.text", "body": "Hello carol"])), lane: .independent, origin: origin)
        let opened = try Command(OpenDMCommand(user: carol), lane: .independent, origin: origin)
        let accepted = try Command(
            MembershipCommand(room: Self.design, action: .join(via: []), firstMessage: FirstMessage(content: ["msgtype": "m.text", "body": "Hello bob"])),
            lane: .serial(.room(Self.design)), origin: origin)

        // Act
        let account = try await source.operations(for: Self.account)
        for command in [message, reaction, users, membership, opened] {
            _ = try await account.submit(command)
        }
        let registeredBeforeTheCreation = await sent.pendingCount(on: Self.account)
        _ = try await account.submit(created)
        let registered = await sent.pendingCount(on: Self.account)
        _ = try await account.submit(accepted)
        let registeredWithTheJoin = await sent.pendingCount(on: Self.account)
        let failingAccount = try await source.operations(for: other)
        _ = try? await failingAccount.submit(refused)
        let registeredOnFailure = await sent.pendingCount(on: other)

        // Assert
        #expect(registeredBeforeTheCreation == 1)
        #expect(registered == 2)
        #expect(registeredWithTheJoin == 3)
        #expect(memory.submitted.map(\.id) == [message.id, reaction.id, users.id, membership.id, opened.id, created.id, accepted.id])
        #expect(registeredOnFailure == 0)
    }

    /// The gateway's command side marks a message send submitted once its submission returned: a later reading that
    /// finds it nowhere drops it.
    @Test func noticingOperationsMarkASendSubmittedOnceItsSubmissionReturned() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sends = SendStatuses()
        let sent = SentNotices(time: time.timeSource, sends: sends, choices: FixedChoices(choice: .notify("Claude Code")), notices: RecordedNotices())
        let source = SendNoticingOperations(base: MemoryOperationsSource(accounts: [Self.account: MemoryOperations(trace: StepTrace())]), sends: sent)
        let origin = CommandOrigin.agentAccess(
            AgentAccessOrigin(client: Self.client, tool: try CommandTag("send_message"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32))))
        let message = try Self.send("m.room.message", origin: origin)
        await sent.follow([Self.account])
        await time.settle()

        // Act
        _ = try await source.operations(for: Self.account).submit(message)
        let registered = await sent.pendingCount(on: Self.account)
        sends.set(message.id, .unknown, on: Self.account)
        await time.settle()
        let afterGone = await sent.pendingCount(on: Self.account)
        await sent.stop()
        await time.settle()

        // Assert
        #expect(registered == 1)
        #expect(afterGone == 0)
    }

    /// A `sync.sendRoomEvent` command of `eventType` in Design from `origin`.
    private static func send(_ eventType: String, origin: CommandOrigin) throws -> Command {
        try Command(
            SendRoomEventCommand(room: design, transaction: .generate(), eventType: try EventType(eventType), content: JSONObject()), lane: .serial(.room(design)),
            origin: origin)
    }
}

/// Send statuses set by the test; each change wakes the account's listeners. With a gate, every read parks at it, as
/// the production reads suspend at the inbox walk and the store reads, and answers with the status set when it passes.
private final class SendStatuses: SendStatusSource {
    /// The statuses and listeners.
    private let state = Mutex(SendState())
    /// Where each read parks before it answers, when the test holds the reads.
    private let gate: ClockFreeLatch?

    /// Statuses whose reads park at `gate` when given.
    init(gate: ClockFreeLatch? = nil) {
        self.gate = gate
    }

    /// Sets the status of `command` on `account` and wakes its listeners.
    func set(_ command: CommandID, _ reading: SendReading, on account: AccountKey) {
        let listeners = state.withLock { state in
            state.readings[command] = reading
            return state.listeners[account, default: []]
        }
        for listener in listeners {
            listener.yield(())
        }
    }

    /// The status of `command` once the gate lets the read through, pending until set.
    func send(_ command: CommandID, on account: AccountKey) async throws(StoreFailure) -> SendReading {
        await gate?.pass()
        return state.withLock { $0.readings[command] ?? .pending }
    }

    /// A stream woken at every `set` of `account`.
    func changes(of account: AccountKey) -> TrackedStream<Void> {
        let pair = TrackedStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.listeners[account, default: []].append(pair.continuation) }
        return pair.stream
    }
}

/// The statuses and listeners of `SendStatuses`.
private struct SendState: Sendable {
    /// The statuses by command.
    var readings: [CommandID: SendReading] = [:]
    /// The listeners by account.
    var listeners: [AccountKey: [TrackedStream<Void>.Continuation]] = [:]
}

/// One choice for every client and account.
private struct FixedChoices: SendNoticeChoices {
    /// The choice.
    let choice: SendNoticeChoice

    /// `choice`.
    func choice(of client: ClientKey, on account: AccountKey) async -> SendNoticeChoice {
        choice
    }
}
