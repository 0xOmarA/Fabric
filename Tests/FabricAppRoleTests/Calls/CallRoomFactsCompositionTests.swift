import AppKit
import FabricAppRole
import FabricCore
import FabricProtocol
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// What the call surfaces of the production composition read from the call's room (DESIGN.md 3.25.3 to 3.25.5): the
/// peer's name from the room's members, not the room list; the ended window's Call Back under the placing fact,
/// read for the invite's type on the wire; the ring's Accept under the answering fact; the account on the mirror with
/// two accounts signed in; and the name capsule showing the call's conversation in the main window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallRoomFactsCompositionTests {
    /// Alice's display name in the first room.
    nonisolated private static let aliceName = "Alice Liddell"

    /// A video call placed in a room named "Room 0" is titled with Alice's display name from the room's members, and the
    /// window's name capsule shows that conversation again after the user moved to another one.
    @Test func callWindowIsNamedFromTheMembersAndItsCapsuleShowsTheConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [Self.named]])
        let calls = open.session.calls
        let room = open.rooms[0]
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.session.callPeer == .known(room, .user(AppScene.alice)) && open.window.conversation != .none }
        open.window.perform(.startVideoCall)
        await open.scene.settle { calls.coordinator.window(for: room) != nil }
        open.session.open(open.rooms[1], origin: .keyboard)
        let window = calls.coordinator.window(for: room)
        let title = window?.window?.title
        window?.callViewController.loadViewIfNeeded()
        let capsule = window.flatMap { Self.button(identified: "nameCapsule", in: $0.callViewController.view) }

        // Act
        capsule?.performClick(nil)
        let shown = open.session.shownRoom
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(title == "Call with \u{2068}\(Self.aliceName)\u{2069}")
        #expect(capsule != nil)
        #expect(shown == room)
    }

    /// An answered call that ends keeps its window with Close, and with Call Back exactly where the room lets the user
    /// send the invite's type on the wire: absent where `m.call.invite` is above the user's level, shown in an encrypted
    /// room where only `m.call.invite` is (the wire type is `m.room.encrypted`), absent there where
    /// `m.room.encrypted` is. Placing a call where Call Back is absent sends nothing.
    @Test(arguments: PlacingRoom.allCases)
    func endedWindowOffersCallBackUnderThePlacingFact(_ placing: PlacingRoom) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: placing.state])
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await calls.registry.answer(in: room, capture: CapturePlan(audio: .receiveOnly, video: .none))
        await open.scene.settle { calls.coordinator.window(for: room) != nil }

        // Act
        await calls.registry.hangUp(in: room)
        await open.scene.settle { calls.coordinator.window(for: room)?.callViewController.content.layout == .ended }
        let actions = calls.coordinator.window(for: room)?.callViewController.content.endedActions.map(\.control)
        let started = await calls.start(.voice, in: room)
        if case .placed = started {
            await calls.registry.hangUp(in: room)
        }
        await open.close()

        // Assert
        #expect(actions == (placing.callBack ? [.close, .callBack] : [.close]))
        #expect((started == .belowInviteLevel) == !placing.callBack)
    }

    /// A call that rings in a room whose power levels refuse the user `m.call.answer` reaches the surfaces with the
    /// answering fact false, so the mirror draws Decline alone; the peer is named from the room's members, and with two
    /// accounts signed in the called account is named too.
    @Test func ringingCallReadsTheAnsweringFactThePeerAndTheAccount() async throws {
        // Arrange
        let refusing = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{"m.call.answer":50}}"#)
        let photo = try MxcUri("mxc://example.org/tern")
        let member = SceneState(
            type: "m.room.member", content: #"{"membership":"join","displayname":"\#(Self.aliceName)","avatar_url":"\#(photo.rawValue)"}"#,
            stateKey: AppScene.alice.rawValue)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [refusing, member]])
        let calls = open.session.calls
        let room = open.rooms[0]
        calls.signedInAccounts = 2

        // Act
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.roomFacts(of: room) != nil }
        let facts = calls.coordinator.roomFacts(of: room)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(facts == CallRoomFacts(
            peerName: UserText(Self.aliceName), placing: true, answering: false, account: UserText(AppScene.me.rawValue),
            peer: AppScene.alice, peerPhoto: photo))
    }

    /// A call in a room whose power levels refuse the user `m.call.negotiate` hands the registry that refusal with the
    /// room's other facts, and a room with no such entry the permission, so a restart the server would refuse is not sent.
    @Test(arguments: [true, false])
    func callRoomFactsTellTheRegistryWhetherTheRoomAllowsNegotiation(_ refusing: Bool) async throws {
        // Arrange
        let entry = refusing ? #""m.call.negotiate":50"# : #""m.call.answer":0"#
        let levels = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{\#(entry)}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [levels, Self.named]])
        let calls = open.session.calls
        let room = open.rooms[0]
        let expected: NegotiationPower = refusing ? .refused : .allowed

        // Act
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle(untilAsync: { await calls.registry.negotiationPower(in: room) == expected })
        let power = await calls.registry.negotiationPower(in: room)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(power == expected)
    }

    /// Alice's member event naming her.
    private static var named: SceneState {
        SceneState(type: "m.room.member", content: #"{"membership":"join","displayname":"\#(aliceName)"}"#, stateKey: AppScene.alice.rawValue)
    }

    /// Alice's version 1 voice invite for the account, describing her one `m.usermedia` stream.
    private static func aliceInvite() throws -> CallSignal {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: try CallID("facts-call"), sender: CallParty(user: AppScene.alice, party: try CallPartyID("alicedev")),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .user(AppScene.me), media: offer.offeredMedia, streams: streams)))
    }

    /// The button under `view` whose identifier is `identifier`.
    private static func button(identified identifier: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.identifier?.rawValue == identifier {
            return button
        }
        return view.subviews.lazy.compactMap { button(identified: identifier, in: $0) }.first
    }
}

/// A two-member room's power levels and whether they let the user place a call.
enum PlacingRoom: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// No power levels: the room version's defaults let every member send events.
    case defaults
    /// `m.call.invite` above the user's level in an unencrypted room.
    case inviteAboveLevel
    /// An encrypted room where only `m.call.invite` is above the user's level: the server checks `m.room.encrypted`.
    case encryptedInviteAboveLevel
    /// An encrypted room where `m.room.encrypted` is above the user's level.
    case encryptedAboveLevel

    /// The room's extra state.
    var state: [SceneState] {
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        switch self {
        case .defaults: return []
        case .inviteAboveLevel: return [Self.levels(#""m.call.invite":50"#)]
        case .encryptedInviteAboveLevel: return [encryption, Self.levels(#""m.call.invite":50"#)]
        case .encryptedAboveLevel: return [encryption, Self.levels(#""m.room.encrypted":50"#)]
        }
    }

    /// Whether Call Back is offered.
    var callBack: Bool {
        switch self {
        case .defaults, .encryptedInviteAboveLevel: true
        case .inviteAboveLevel, .encryptedAboveLevel: false
        }
    }

    /// Power levels giving Alice 100 and `events` its one entry.
    private static func levels(_ entry: String) -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{\#(entry)}}"#)
    }

    /// The case's name in the test report.
    var testDescription: String { rawValue }
}
