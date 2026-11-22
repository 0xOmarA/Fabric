import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import FabricWork
import Testing

/// ES 1.4.7's Calls row for incoming calls (CR-W12-74, N03): answering sends `m.call.answer` and declining
/// `m.call.reject` or `m.call.hangup`, which are not `m.room.message`, and `guest_access.md` lets a guest send them only
/// from v1.2. An account not offered calls (`placeCall`) is therefore never presented an invite: the intake hands the
/// registry none, so no ring mirror, call window, Answer or Decline exists, and a notification's Answer or Decline sends
/// nothing. A guest on v1.2 and a member are presented and answer as before.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestIncomingCallTests {
    /// The account calls' admission, over a real store, the production intake and a real registry: an invite stored
    /// after the intake started reaches the registry for an account offered calls; for a guest on v1.1 it is reported as
    /// `callNotOffered` and never reaches the registry.
    @Test(arguments: [StateWriteGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func intakePresentsAnInviteOnlyToAnAccountOfferedCalls(_ entry: StateWriteGateCase) async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!call:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        let readers = try scene.readers(of: account.key)
        let registry = CallSessionRegistry(ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: AcceptingSignals(), iceServers: NoTurn(), time: scene.time.timeSource)
        let start = await CallIntake.start(of: readers)
        try await scene.sync([.callInvite("$invite:fabric.test", call: "rung", in: room, at: 1_700_000_200_000)], in: account.key)
        let capabilities = LiveCapabilities(
            AccountCapabilities(access: entry.access == .guest ? .guest : .member, versions: .known(SupportedVersions(versions: entry.versions))))
        let recording = RecordedMilestones(wake: scene.wake)
        let updates = scene.record(await registry.updates())
        let intake = CallIntake(
            readers: readers, feed: ChangeFeed(), registry: registry, turn: nil, time: scene.time.timeSource, start: start,
            admission: AccountCalls.inviteAdmission(capabilities: capabilities, recording: recording))

        // Act
        let running = scene.start("test.intake") { await intake.run() }
        let arrival = await Self.firstArrival(in: scene, updates: updates, recording: recording)
        running.cancel()
        updates.stop()
        let sessions = await registry.sessions()

        // Assert
        #expect(arrival == (entry.offered ? .presented : .notOffered))
        #expect(sessions.map(\.call.call) == (entry.offered ? [try CallID("rung")] : []))
        #expect(recording.milestones == (entry.offered ? [] : [.callNotOffered(room: room)]))
    }

    /// The account calls the production composition builds give their intake the account's admission: it refuses an
    /// invite for a guest on v1.1, reporting `callNotOffered`, and admits one for a guest on v1.2 and a member.
    @Test(arguments: [StateWriteGateCase.guestOnOne, .guestOnTwo, .memberOnOne])
    func composedIntakeAdmitsInvitesOnlyForAnAccountOfferedCalls(_ entry: StateWriteGateCase) async throws {
        // Arrange
        let open = try await Self.launch(entry, extra: [])
        let room = open.rooms[0]

        // Act
        let intake = open.session.calls.intake
        let availability = await open.scene.settled { await intake.admits(inviteIn: room) }
        let refusals = open.scene.milestones.milestones.filter { $0.kind == "callNotOffered" }
        await open.close()

        // Assert
        #expect(availability == (entry.offered ? .answerable : .notOffered))
        #expect(refusals == (entry.offered ? [] : [.callNotOffered(room: room)]))
    }

    /// A notification's Answer or Decline for an invite the store holds reads the invite into the registry and answers
    /// or declines it for an account offered calls; for a guest on v1.1 the registry never learns of the call, so
    /// nothing is prepared, answered or declined and no call window opens.
    @Test(arguments: [
        CallActionCase(account: .guestOnOne, action: .answer), CallActionCase(account: .guestOnOne, action: .decline),
        CallActionCase(account: .guestOnTwo, action: .answer), CallActionCase(account: .guestOnTwo, action: .decline),
    ])
    func notificationCallActionReachesTheCallOnlyWhenTheAccountIsOfferedCalls(_ entry: CallActionCase) async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let call = try CallID("stored-call")
        let open = try await Self.launch(entry.account, extra: [.callInvite("$invite:fabric.test", call: "stored-call", in: room, at: 1_700_000_100_000)])
        let calls = open.session.calls

        // Act
        await open.scene.settled { await calls.handle(entry.action, call: call, in: room) }
        let sessions = await calls.registry.sessions()
        let outcome = await calls.registry.outcome(of: CallKey(room: room, call: call))
        let prepared = open.scene.callMedia.engine.prepared
        let windows = calls.coordinator.windowRooms
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect((!sessions.isEmpty || outcome != nil) == entry.account.offered)
        #expect(entry.account.offered || prepared.isEmpty)
        #expect(entry.account.offered || windows.isEmpty)
        #expect(entry.account.offered || !kinds.contains(SendRoomEventKind.id.rawValue))
    }

    /// A notification's Answer or Decline names its own call: when another call of the room is the one presented here
    /// (the caller's earlier invite, or someone else's), that one is neither answered nor declined. Before, both acted on
    /// whatever call the room had, so Answer on one notification could connect to another call and Decline reject it.
    @Test(arguments: [CallAction.answer, .decline])
    func aNotificationsActionForAnotherCallLeavesThePresentedOneAlone(_ action: CallAction) async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let ringing = try CallID("stored-call")
        let another = try CallID("another-call")
        let open = try await Self.launch(.memberOnOne, extra: [.callInvite("$invite:fabric.test", call: "stored-call", in: room, at: 1_700_000_100_000)])
        let calls = open.session.calls
        await open.scene.settled { await calls.handle(.open, call: ringing, in: room) }
        let presented = await calls.registry.sessions().map(\.call)

        // Act
        await open.scene.settled { await calls.handle(action, call: another, in: room) }
        let sessions = await calls.registry.sessions()
        let outcome = await calls.registry.outcome(of: CallKey(room: room, call: ringing))
        let prepared = open.scene.callMedia.engine.prepared
        await open.close()

        // Assert
        try #require(presented == [CallKey(room: room, call: ringing)], "the stored invite was not presented: \(presented)")
        #expect(sessions.map(\.call) == [CallKey(room: room, call: ringing)])
        #expect(sessions.map { CallPhaseName($0.phase) } == [.incoming])
        #expect(outcome == nil)
        #expect(prepared.isEmpty)
    }

    /// A notification's Answer or Decline whose call's invite cannot be read (the store fails): nothing is answered or
    /// declined, and the action says the call could not be read, so the window tells the person instead of opening the
    /// conversation with no call and no word while the caller's phone rings on.
    @Test(arguments: [CallAction.answer, .decline])
    func aNotificationsActionWhoseInviteCannotBeReadSaysSo(_ action: CallAction) async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let call = try CallID("stored-call")
        let open = try await Self.launch(.memberOnOne, extra: [.callInvite("$invite:fabric.test", call: "stored-call", in: room, at: 1_700_000_100_000)])
        let calls = open.session.calls
        calls.inviteRead = { _ throws(StoreFailure) in
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the invite could not be read"))
        }

        // Act
        let handled = await open.scene.settled { await calls.handle(action, call: call, in: room) }
        let sessions = await calls.registry.sessions()
        let prepared = open.scene.callMedia.engine.prepared
        await open.close()

        // Assert
        #expect(handled == .inviteUnreadable)
        #expect(sessions.isEmpty)
        #expect(prepared.isEmpty)
    }

    /// The members of a one-to-one conversation cannot be read when Call is pressed: who the call would go to is
    /// unreadable, not "not one to one", and the press ends saying the conversation could not be read, so the person
    /// is not told the conversation has more than one other person. Before, a failed read was taken for a room that is
    /// not one to one: the button turned disabled and the press said so.
    @Test func aCallWhoseMembersCannotBeReadSaysSoRatherThanNotOneToOne() async throws {
        // Arrange
        let open = try await Self.launch(.memberOnOne, extra: [])
        let room = open.rooms[0]
        let calls = open.session.calls
        let readable = await calls.peer(in: room)
        calls.membersRead = { _ throws(StoreFailure) in
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the members could not be read"))
        }

        // Act
        let peer = await calls.peer(in: room)
        let outcome = await calls.start(.voice, in: room)
        await open.close()

        // Assert
        guard case .user = readable else {
            Issue.record("the conversation is not one to one before the read fails: \(readable)")
            return
        }
        #expect(peer == .unreadable)
        #expect(outcome == .peerUnreadable)
    }

    /// The suite bundle's call waits until its conversation is one to one (`peerOnceOneToOne`, ES-S5): members that
    /// could not be read are waited on as a conversation that is not one to one yet is, and read again at the next
    /// commit, which finds Alice. Before, the wait ended at the failed read, and the call that followed placed nothing.
    @Test func aSuiteCallWaitsOutMembersThatCouldNotBeRead() async throws {
        // Arrange
        let open = try await Self.launch(.memberOnOne, extra: [])
        await open.commandsSettled()
        open.session.showNoRoom()
        let room = open.rooms[0]
        let calls = open.session.calls
        let feed = ChangeFeed()
        let commit = CommitRecord(commitSeq: try CommitSeq(900), generation: try FabricCore.OwnershipGeneration(1), origin: .otherProcess, changes: .everything)
        let reads = MemberReads()
        calls.membersRead = { _ throws(StoreFailure) in
            reads.count += 1
            guard reads.count > 1 else {
                feed.publish(commit)
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the members could not be read"))
            }
        }

        // Act
        let peer = await open.scene.settled { await calls.peerOnceOneToOne(in: room, feed: feed) }
        await open.close()

        // Assert
        #expect(reads.count == 2)
        #expect(peer == AppScene.alice)
    }

    /// What reached the intake's far side first, settling `scene` until either came: the registry's first session or
    /// the admission's refusal (whose milestone wakes the scene); `nothing`, with the issue recorded, when the scene comes
    /// to rest with neither.
    static func firstArrival(
        in scene: AppScene, updates: SceneRecording<CallSessionSnapshot>, recording: RecordedMilestones
    ) async -> InviteArrival {
        await scene.settle { !updates.elements.isEmpty || recording.index(of: "callNotOffered") != nil }
        if !updates.elements.isEmpty {
            return .presented
        }
        return recording.index(of: "callNotOffered") == nil ? .nothing : .notOffered
    }

    /// Launches the window over one room of the account's user and Alice holding `extra`, for the account and server
    /// facts of `entry`, and runs until the session's capabilities read those facts.
    static func launch(_ entry: StateWriteGateCase, extra: [SceneMessage]) async throws -> OpenWindow {
        let facts = try MediaEndpointCompositionTests.facts(versions: entry.versions)
        let open = try await OpenWindow.launch(rooms: 1, extra: extra, access: entry.access) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        return open
    }
}

/// How many times a call read a conversation's members.
@MainActor
final class MemberReads {
    /// The reads so far.
    var count = 0
}

/// What the intake did with an invite, as the test first saw it.
enum InviteArrival: Sendable, Equatable {
    /// The registry presented it.
    case presented
    /// The admission refused it (`callNotOffered`).
    case notOffered
    /// The waits ended without either.
    case nothing
}

/// One account and one notification call action.
struct CallActionCase: Sendable, CustomTestStringConvertible {
    /// The account and its server.
    let account: StateWriteGateCase
    /// The action.
    let action: CallAction

    /// The case, for the test's name.
    var testDescription: String {
        "\(account.testDescription), \(action == .answer ? "Answer" : "Decline")"
    }
}
