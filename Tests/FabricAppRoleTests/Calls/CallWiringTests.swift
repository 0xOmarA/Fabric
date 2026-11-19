import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import FabricWork
import Foundation
import Synchronization
import Testing

/// The calls of the app role composed over the production registry, signalling, intake and surfaces (ES 1.6.1, 1.6.4,
/// 1.6.7), with an engine that answers at once instead of WebRTC: call events reach the registry from the store, its
/// signals reach the store as sends on the call's lane whose progress is read back, and the Room menu and a
/// notification's call action drive it.
@MainActor
@Suite(.scratchDirectory)
struct CallWiringTests {
    /// An invite the store receives after the intake's start reaches the registry as an incoming call; one stored before
    /// the start does not.
    @Test func intakeHandsAnInviteStoredAfterItsStartToTheRegistry() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        try await scene.sync([.callInvite("$old:fabric.test", call: "old-call", in: room, at: 1_700_000_100_000)], in: account.key)
        let readers = try scene.readers(of: account.key)
        let registry = CallSessionRegistry(ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: AcceptingSignals(), iceServers: NoTurn(), time: scene.time.timeSource)
        let start = await CallIntake.start(of: readers)
        try await scene.sync([.callInvite("$new:fabric.test", call: "new-call", in: room, at: 1_700_000_200_000)], in: account.key)
        let updates = await registry.updates()
        let intake = CallIntake(readers: readers, feed: ChangeFeed(), registry: registry, turn: nil, time: scene.time.timeSource, start: start)

        // Act
        let changes = scene.record(updates)
        let running = scene.start("test.intake") { await intake.run() }
        let first = await scene.element(0, of: changes)
        running.cancel()
        changes.stop()
        let sessions = await registry.sessions()

        // Assert
        #expect(first?.call == CallKey(room: room, call: try CallID("new-call")))
        #expect(sessions.map(\.call.call) == [try CallID("new-call")])
        #expect(Self.isIncoming(sessions.first?.phase))
    }

    /// Leaving this Mac (a quit, a sign-out) is not declining: an invite ringing here that nobody here answered stops
    /// ringing here and sends nothing, so it rings on on the person's other devices, where a reject would have ended it.
    @Test func leavingEndsARingingInviteHereWithoutDecliningIt() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        let readers = try scene.readers(of: account.key)
        let signals = RecordingSignals()
        let registry = CallSessionRegistry(ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: signals, iceServers: NoTurn(), time: scene.time.timeSource)
        let start = await CallIntake.start(of: readers)
        try await scene.sync([.callInvite("$ring:fabric.test", call: "ringing", in: room, at: 1_700_000_200_000)], in: account.key)
        let updates = await registry.updates()
        let intake = CallIntake(readers: readers, feed: ChangeFeed(), registry: registry, turn: nil, time: scene.time.timeSource, start: start)
        let changes = scene.record(updates)
        let running = scene.start("test.intake") { await intake.run() }
        _ = await scene.element(0, of: changes)
        running.cancel()
        changes.stop()
        let ringing = await registry.sessions()

        // Act
        await AccountCalls.endForLeaving(registry)
        let after = await registry.sessions()

        // Assert
        #expect(Self.isIncoming(ringing.first?.phase))
        #expect(after.allSatisfy { $0.phase.activity == .finished })
        #expect(signals.sent.isEmpty, "\(signals.sent.map(\.kind))")
    }

    /// A signal is recorded as a send on its call's lane; the transmit attempt and the delivery are reported as the
    /// send's row moves to sending and to sent; a send the server refused (`M_FORBIDDEN`) is reported refused, one the
    /// send queue gave up on unanswered.
    @Test func signalsReportTransmitDeliveryAndFailureAsTheSendsProgress() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        try await scene.sync([.text("$delivered:fabric.test", in: room, body: "placed", at: 1_700_000_100_000)], in: account.key)
        let commands = RecordedCommands()
        let signals = RoomCallSignals(commands: commands, readers: try scene.readers(of: account.key), feed: ChangeFeed())
        let progress = RecordedProgress()
        let call = CallKey(room: room, call: try CallID("call-1"))
        try await signals.submit(OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .hangup(.userHangup)), reporter: progress.reporter(0))
        try await signals.submit(OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .reject), reporter: progress.reporter(1))
        try await signals.submit(
            OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .hangup(.iceTimeout)), reporter: progress.reporter(2))
        let sends = try commands.sends()

        // Act
        try await Self.place(sends[0].transaction, phase: 4, event: nil, room: room, scene: scene, account: account.key)
        await signals.check()
        let afterSending = progress.reports(0)
        try await Self.place(sends[0].transaction, phase: 5, event: try EventId("$delivered:fabric.test"), room: room, scene: scene, account: account.key)
        try await Self.place(
            sends[1].transaction, phase: 7, event: nil, failure: #"{"failure":"rejected","code":"M_FORBIDDEN"}"#, room: room, scene: scene,
            account: account.key)
        try await Self.place(sends[2].transaction, phase: 7, event: nil, failure: #"{"failure":"noAnswer"}"#, room: room, scene: scene, account: account.key)
        await signals.check()

        // Assert
        #expect(sends.map(\.lane) == [.call(call.call), .call(call.call), .call(call.call)])
        #expect(sends.map(\.eventType.rawValue) == ["m.call.hangup", "m.call.reject", "m.call.hangup"])
        #expect(commands.lanes == [.serial(.call(room, call.call)), .serial(.call(room, call.call)), .serial(.call(room, call.call))])
        #expect(afterSending == [.transmitAttempted])
        #expect(progress.reports(0) == [.transmitAttempted, .delivered(try EventId("$delivered:fabric.test"))])
        #expect(progress.reports(1) == [.failed(.refused)])
        #expect(progress.reports(2) == [.failed(.unanswered)])
        #expect(signals.followed == 0)
    }

    /// A send the trust policy holds for a changed identity is cancelled and reported as held for the identity, at once:
    /// the call cannot wait for the user's decision. A send blocked for another reason is still waited for.
    @Test func sendHeldForAnIdentityIsCancelledAndReported() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        let commands = RecordedCommands()
        let signals = RoomCallSignals(commands: commands, readers: try scene.readers(of: account.key), feed: ChangeFeed())
        let progress = RecordedProgress()
        let call = CallKey(room: room, call: try CallID("call-1"))
        try await signals.submit(OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .hangup(.userHangup)), reporter: progress.reporter(0))
        try await signals.submit(OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .reject), reporter: progress.reporter(1))
        let sends = try commands.sends()

        // Act
        try await Self.place(sends[0].transaction, phase: 6, event: nil, failure: #"{"block":"trustPolicy"}"#, room: room, scene: scene, account: account.key)
        try await Self.place(
            sends[1].transaction, phase: 6, event: nil, failure: #"{"block":"contentTooLarge","bytes":70000}"#, room: room, scene: scene,
            account: account.key)
        await signals.check()

        // Assert
        #expect(progress.reports(0) == [.failed(.identityUnconfirmed)])
        #expect(progress.reports(1).isEmpty)
        #expect(try commands.cancelled() == [sends[0].transaction])
        #expect(signals.followed == 1)
    }

    /// A read of the signals' sends fails at the commit that carried a send's progress, and no further commit comes: a
    /// second later the sender reads again by itself and reports the transmit attempt.
    @Test func signalsReadAgainAfterAFailedRead() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        let feed = ChangeFeed()
        let commands = RecordedCommands()
        let signals = RoomCallSignals(commands: commands, readers: try scene.readers(of: account.key), feed: feed, time: scene.time.timeSource)
        let progress = RecordedProgress()
        let call = CallKey(room: room, call: try CallID("call-1"))
        let running = scene.start("test.signals") { await signals.run() }
        try await signals.submit(OutgoingCallSignal(call: call, party: try CallPartyID("fabricdev"), kind: .hangup(.userHangup)), reporter: progress.reporter(0))
        let sends = try commands.sends()
        try await Self.place(sends[0].transaction, phase: 99, event: nil, room: room, scene: scene, account: account.key, feed: feed)
        await scene.time.settle()
        let afterFailure = progress.reports(0)
        try await Self.place(sends[0].transaction, phase: 4, event: nil, room: room, scene: scene, account: account.key)

        // Act
        await scene.time.advance(by: .seconds(1))
        let after = progress.reports(0)
        running.cancel()

        // Assert
        #expect(afterFailure.isEmpty)
        #expect(after == [.transmitAttempted])
    }

    /// Room › Start Voice Call is offered in a room of the account's user and one other, not in a room of three; it
    /// places a voice call to the other user, whose invite is sent on the call's lane and whose window opens.
    @Test func startVoiceCallIsOfferedInAOneToOneRoomAndPlacesTheCall() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, crowdedIn: [1])
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { open.session.callPeer == .known(open.rooms[1], .notOneToOne) && open.window.conversation != .none }
        let offeredInCrowdedRoom = open.window.canPerform(.startVoiceCall)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.session.callPeer == .known(open.rooms[0], .user(AppScene.alice)) && open.window.conversation != .none }
        let offered = open.window.canPerform(.startVoiceCall)

        // Act
        open.window.perform(.startVoiceCall)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle { open.session.calls.live[open.rooms[0]] != nil }
        let windowOffered = open.window.canPerform(.showCallWindow)
        let windows = open.session.calls.coordinator.windowRooms
        let secondCallOffered = open.window.canPerform(.startVideoCall)
        let plans = open.scene.callMedia.engine.plans
        await open.close()

        // Assert
        #expect(offeredInCrowdedRoom == false)
        #expect(offered)
        #expect(windowOffered)
        #expect(windows == [open.rooms[0]])
        #expect(secondCallOffered == false)
        #expect(plans == [CapturePlan(audio: .microphone, video: .none)])
        #expect(open.scene.milestones.milestones.contains(.callPhase(room: open.rooms[0], phase: .inviting)))
    }

    /// A notification's Answer action for an invite that arrived before the app started answers it: the invite is read
    /// from the store while its call is only invited, the registry answers with the microphone and the answer is sent.
    @Test func answerActionAnswersAnInviteTheStoreHolds() async throws {
        // Arrange
        let invite = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [.callInvite("$invite:fabric.test", call: "stored-call", in: invite, at: 1_700_000_100_000)])
        let call = try CallID("stored-call")

        // Act
        open.window.navigate(to: .call(open.account.key, invite, call, .answer))
        await open.scene.settle { !open.scene.callMedia.engine.prepared.isEmpty }
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        let shown = open.session.shownRoom
        let plans = open.scene.callMedia.engine.plans
        await open.close()

        // Assert
        #expect(shown == invite)
        #expect(plans == [CapturePlan(audio: .microphone, video: .none)])
        #expect(open.scene.milestones.milestones.contains(.callPhase(room: invite, phase: .answering)))
    }

    /// Writes the `outgoing` row of `transaction` at `phase` (DC 12.3 codes), with `event` once sent.
    static func place(
        _ transaction: TransactionId, phase: Int64, event: EventId?, failure: String? = nil, room: RoomId, scene: AppScene, account: AccountKey,
        feed: ChangeFeed = ChangeFeed()
    ) async throws {
        try await scene.writeAsOwner(of: account, projections: false, feed: feed) { txn throws(StoreFailure) in
            guard case .interned(let roomNid) = try txn.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the room is not interned"))
            }
            let eventNid: EventNid? =
                if let event, case .interned(let reference) = try txn.lookup(event) { reference.nid } else { nil }
            try txn.execute(OutgoingRowWrite.upsert, Parameters(transaction.rawValue, roomNid, phase, eventNid, failure), effect: .bookkeeping)
        }
    }

    /// Whether `phase` is a presented invite.
    static func isIncoming(_ phase: CallSessionPhase?) -> Bool {
        guard case .incoming = phase else {
            return false
        }
        return true
    }
}

/// Writes one `outgoing` row of a call signal with its phase, event and failure detail.
enum OutgoingRowWrite: StoreStatement {
    /// Inserts or updates by transaction ID.
    case upsert

    /// The transaction ID, the room, the phase, the event and the failure detail.
    typealias Bindings = Parameters<String, RoomNid, Int64, EventNid?, String?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, content, phase, event_nid, failure, created_commit)
        VALUES (?1, x'00', ?2, 1, 9, 1, x'00', ?3, ?4, ?5, 1)
        ON CONFLICT (txn_id) DO UPDATE SET phase = excluded.phase, event_nid = excluded.event_nid, failure = excluded.failure
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The commands a sender recorded, as the inbox would hold them.
final class RecordedCommands: CommandSubmitter {
    /// The commands, in order.
    private let recorded = Mutex<[Command]>([])

    /// Nothing recorded.
    init() {}

    /// The lanes of the commands, in order.
    var lanes: [Lane] {
        recorded.withLock { $0.map(\.lane) }
    }

    /// Records the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        recorded.withLock { $0.append(command) }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }

    /// The commands as room sends.
    func sends() throws -> [SendRoomEventCommand] {
        try recorded.withLock { $0 }.filter { $0.kind == SendRoomEventCommand.kind }.map { command in
            try SendRoomEventCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
        }
    }

    /// The sends cancelled, by transaction, in order.
    func cancelled() throws -> [TransactionId] {
        try recorded.withLock { $0 }.filter { $0.kind == CancelOutgoingCommand.kind }.map { command in
            try CancelOutgoingCommand(json: try JSONDocument.parse(command.payload.encoded()).root).item
        }
    }
}

/// The progress reports of several signals, by index.
final class RecordedProgress: Sendable {
    /// The reports of each signal.
    private let recorded = Mutex<[Int: [CallSignalProgress]]>([:])

    /// Nothing reported.
    init() {}

    /// A reporter recording under `index`.
    func reporter(_ index: Int) -> CallSignalReporter {
        CallSignalReporter { progress in
            self.record(progress, at: index)
        }
    }

    /// Records one report of the signal at `index`.
    private func record(_ progress: CallSignalProgress, at index: Int) {
        recorded.withLock { $0[index, default: []].append(progress) }
    }

    /// The reports of the signal at `index`, in order.
    func reports(_ index: Int) -> [CallSignalProgress] {
        recorded.withLock { $0[index] ?? [] }
    }
}

/// A signalling path that accepts every send and reports nothing.
struct AcceptingSignals: CallSignalSender {
    /// Accepts the send.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {}

    /// Nothing is pending.
    func cancelPending(_ call: CallKey) async {}
}

/// No TURN server: host and reflexive candidates only.
struct NoTurn: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}
