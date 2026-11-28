import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// What a membership read after a change proves about it (DC 12.1, backbone 4.5, C54): `sync.membership` confirms a
/// change the store has not shown by reading the target's member event back, and a target can have moved on by then (an
/// invited user who already joined). A membership that can only have followed the accepted change counts as the change
/// holding, so the change is not sent again into the server's refusal, whose failed head would hold the room's lane;
/// after a refusal only the change's own membership, or one that satisfies it whatever came before, counts.
@Suite(.scratchDirectory)
struct MembershipReadBackTests {
    /// The account.
    static let me = SendHarness.me
    /// The user every change targets; the harness's room holds no member event of theirs.
    static let carol = try! UserId("@carol:example.org")
    /// How long `sync.membership` waits for the store to show an accepted change before it reads the member event back
    /// (`MembershipKind`'s `observation(30 s)`).
    static let observationDeadline: Duration = .seconds(30)

    /// The W13.1 sweep's `lazy-everywhere` failure, for a member and for a guest (whose invite is the member event's state
    /// write, DC 9.10): the server accepts the invite, the store never shows it (the server left the target's member event
    /// out), and the target joins before the observation deadline. Until the deadline the message queued behind the invite
    /// waits; at the deadline the read-back finds `join`, the invite succeeds without being sent again, and the message
    /// goes out.
    @Test(arguments: [DataCoreProfile.member, .guest])
    func anInviteWhoseTargetJoinedBeforeTheReadBackSucceedsAndTheRoomSendsOn(_ profile: DataCoreProfile) async throws {
        // Arrange
        let harness = try await SendHarness.make(profile: profile)
        harness.server.keepMembers(joiningOnInvite: [Self.carol])
        let invite = try await harness.submit(MembershipCommand(room: SendHarness.room, action: .invite(Self.carol)))
        let message = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("after the invite"))
        try await harness.submit(message)

        // Act
        let run = try await harness.launch(watching: [invite])
        let putsBeforeTheDeadline = harness.server.puts
        await harness.time.advance(by: Self.observationDeadline)
        let outcomes = run.outcomes
        await run.stop()
        let inviteRow = try await harness.intent(invite)

        // Assert
        #expect(putsBeforeTheDeadline.isEmpty)
        #expect(outcomes == [.succeeded])
        #expect(inviteRow == .noRow)
        #expect(harness.server.inviteStatuses == [200])
        #expect(harness.server.puts.map(\.transaction) == [message.transaction])
    }

    /// The membership read back after the server accepted a change (the observation deadline's read-back) counts when it
    /// is the change's own, satisfies it, or cannot be where the change started.
    @Test(arguments: ReadBackRow.afterAcceptance)
    func aMembershipReadBackAfterAnAcceptedChangeCountsOnlyWhenItCanFollowTheChange(_ row: ReadBackRow) async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetRoomStateWithKey.self, always: row.answer)
        let kind = MembershipKind(device: try Self.device(), sender: server, kinds: IntentKindRegistry(), route: .member, versions: AdvertisedVersions.unknown)

        // Act
        let outcome = await kind.verify(.request, MembershipCommand(room: SendHarness.room, action: row.action), trace: TraceID.random())

        // Assert
        #expect(ReadBackVerdict(outcome) == row.verdict)
        #expect(server.count(of: GetRoomStateWithKey.self) == 1)
    }

    /// After the server refused a change, the membership read back counts only when it is the change's own or satisfies
    /// it: a refusal says nothing about where the target was, so an invited user found joined leaves the refusal standing.
    @Test(arguments: ReadBackRow.afterRefusal)
    func aMembershipReadBackAfterARefusalCountsOnlyWhenItIsTheRequestedOne(_ row: ReadBackRow) async throws {
        // Arrange
        let server = AdminServer()
        let refusal = AdminServer.Reply.failure(.rejected(.forbidden, status: 403))
        server.script(InviteUser.self, always: refusal)
        server.script(Kick.self, always: refusal)
        server.script(Ban.self, always: refusal)
        server.script(Unban.self, always: refusal)
        server.script(LeaveRoom.self, always: refusal)
        server.script(GetRoomStateWithKey.self, always: row.answer)
        let kind = MembershipKind(device: try Self.device(), sender: server, kinds: IntentKindRegistry(), route: .member, versions: AdvertisedVersions.unknown)

        // Act
        let verdict: ReadBackVerdict
        do throws(RemoteFailure) {
            _ = try await kind.runRemote(.request, MembershipCommand(room: SendHarness.room, action: row.action), trace: TraceID.random())
            verdict = .held
        } catch {
            verdict = .notHeld
        }

        // Assert
        #expect(verdict == row.verdict)
        #expect(server.count(of: GetRoomStateWithKey.self) == 1)
    }

    /// The store showing an invited user already joined (a sync that carried their join but never the invite) observes
    /// the invite, and a membership the invite can start from does not.
    @Test(arguments: [("join", ObservationState.observed), ("invite", .observed), ("leave", .notYet)])
    func anInviteIsObservedWhenTheStoreShowsAMembershipThatFollowsIt(_ stored: String, _ expected: ObservationState) async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!seen:example.org")
        let carol = try RoomEvents.state(
            "m.room.member", Self.carol.rawValue, #"{"membership":"\#(stored)"}"#, id: "$carol-\(stored)", in: room)
        try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [carol])
        let kind = MembershipKind(device: try Self.device(), sender: AdminServer(), kinds: IntentKindRegistry(), route: .member, versions: AdvertisedVersions.unknown)
        let payload = MembershipCommand(room: room, action: .invite(Self.carol))

        // Act
        let state = try await harness.read { snapshot throws(StoreFailure) in try kind.isObserved(.request, payload, in: snapshot) }

        // Assert
        #expect(state == expected)
    }

    /// The account's device.
    static func device() throws -> OwnDevice {
        OwnDevice(user: me, device: try DeviceId("READBACKDEVICE"), account: try AccountKey("0123456789abcdef0123456789abcdef"))
    }
}

/// Whether a read-back counted the change as holding.
enum ReadBackVerdict: Sendable, Equatable {
    /// The change holds.
    case held
    /// It does not (or not provably).
    case notHeld

    /// The verdict of a verification outcome; an indeterminate read is not a verdict the rows expect.
    init(_ outcome: VerificationOutcome<MembershipAnswer>) {
        switch outcome {
        case .present: self = .held
        case .absent, .indeterminate: self = .notHeld
        }
    }
}

/// One change, the target's membership read back (nil: no member event, 404) and the expected verdict.
struct ReadBackRow: Sendable, CustomTestStringConvertible {
    /// The change.
    let action: MembershipAction
    /// The membership the member event states.
    let read: String?
    /// Whether the change counts as holding.
    let verdict: ReadBackVerdict

    /// The server's answer to the read.
    var answer: AdminServer.Reply {
        read.map { .json(#"{"membership":"\#($0)"}"#) } ?? .failure(.rejected(.notFound, status: 404))
    }

    /// The change and the membership read, for the test report.
    var testDescription: String {
        "\(String(decoding: action.jsonValue().encoded(), as: UTF8.self)) read \(read ?? "nothing")"
    }

    /// A row for `action`.
    private init(_ action: MembershipAction, _ read: String?, _ verdict: ReadBackVerdict) {
        self.action = action
        self.read = read
        self.verdict = verdict
    }

    /// The table after an accepted change: the change's own membership and one that satisfies it count, a membership the
    /// change can start from does not, any other can only have followed the change and counts.
    static let afterAcceptance: [ReadBackRow] = {
        let carol = MembershipReadBackTests.carol
        return [
            ReadBackRow(.invite(carol), "invite", .held), ReadBackRow(.invite(carol), "join", .held),
            ReadBackRow(.invite(carol), "ban", .held), ReadBackRow(.invite(carol), "leave", .notHeld),
            ReadBackRow(.invite(carol), nil, .notHeld), ReadBackRow(.invite(carol), "knock", .notHeld),
            ReadBackRow(.kick(carol), "leave", .held), ReadBackRow(.kick(carol), nil, .held), ReadBackRow(.kick(carol), "ban", .held),
            ReadBackRow(.kick(carol), "join", .notHeld), ReadBackRow(.kick(carol), "invite", .notHeld),
            ReadBackRow(.unban(carol), "leave", .held), ReadBackRow(.unban(carol), "invite", .held), ReadBackRow(.unban(carol), "join", .held),
            ReadBackRow(.unban(carol), "ban", .notHeld),
            ReadBackRow(.ban(carol), "ban", .held), ReadBackRow(.ban(carol), "leave", .notHeld), ReadBackRow(.ban(carol), "join", .notHeld),
            ReadBackRow(.ban(carol), nil, .notHeld),
            ReadBackRow(.join(via: []), "join", .held), ReadBackRow(.join(via: []), "ban", .held), ReadBackRow(.join(via: []), "leave", .notHeld),
            ReadBackRow(.leave, "leave", .held), ReadBackRow(.leave, "ban", .held), ReadBackRow(.leave, "join", .notHeld),
            ReadBackRow(.knock(via: []), "knock", .held), ReadBackRow(.knock(via: []), "invite", .held), ReadBackRow(.knock(via: []), "join", .held),
            ReadBackRow(.knock(via: []), "leave", .notHeld),
            ReadBackRow(.invite(carol), "custom", .notHeld),
        ]
    }()

    /// The table after a refused change: only the change's own membership and one that satisfies it count. A missing
    /// member event is the target's leave, but not the account's own: a server hides a room's state from a user it holds
    /// invited, so a refused decline stays refused (N28L-9).
    static let afterRefusal: [ReadBackRow] = {
        let carol = MembershipReadBackTests.carol
        return [
            ReadBackRow(.invite(carol), "invite", .held), ReadBackRow(.invite(carol), "join", .notHeld), ReadBackRow(.invite(carol), "ban", .notHeld),
            ReadBackRow(.kick(carol), "leave", .held), ReadBackRow(.kick(carol), "ban", .held), ReadBackRow(.kick(carol), "join", .notHeld),
            ReadBackRow(.unban(carol), "leave", .held), ReadBackRow(.unban(carol), "join", .notHeld), ReadBackRow(.unban(carol), "invite", .notHeld),
            ReadBackRow(.ban(carol), "ban", .held), ReadBackRow(.ban(carol), "leave", .notHeld),
            ReadBackRow(.leave, "leave", .held), ReadBackRow(.leave, "ban", .held), ReadBackRow(.leave, "join", .notHeld),
            ReadBackRow(.leave, nil, .notHeld), ReadBackRow(.kick(carol), nil, .held),
        ]
    }()
}
