import AppKit
import FabricAppRole
import FabricCore
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// What the main window draws for the account's calls, through the production composition and window (DESIGN.md 3.25.1
/// to 3.25.3, 3.25.6): the call window's Share My Screen opening the system's picker, the in-call item following the
/// call on the scene's clock, the call capsule while the call window is hidden, the ring mirror at the foot of the list
/// pane, and the header's Join under the answering fact. The scene's scripted engine and picker stand in for WebRTC and
/// `SCContentSharingPicker`; no device is opened and nothing asks for access.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallShellCompositionTests {
    /// The call window's Share My Screen in a connected version 1 call whose peer describes its streams shows the system's
    /// picker: closing it changes nothing, and choosing a window adds it as the call's `m.screenshare` stream.
    @Test func shareMyScreenInTheCallWindowShowsThePickerAndShares() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let engine = open.scene.callMedia.engine
        let picker = open.scene.callMedia.picker
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room)?.callViewController.content.state(of: .screenShare)?.isEnabled == true }
        let control = try #require(calls.coordinator.window(for: room)?.callViewController.button(for: .screenShare))
        picker.choice = nil

        // Act
        control.performClick(nil)
        await open.scene.settle { picker.shown == 1 }
        let afterCancel = engine.addedVideos
        picker.choice = "window-7"
        control.performClick(nil)
        await open.scene.settle { !engine.addedVideos.isEmpty }
        let added = engine.addedVideos
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(afterCancel.isEmpty)
        #expect(picker.shown == 2)
        #expect(added == [AddedVideo(stream: LocalStream.screenShareID, source: .screen(ScreenShareSelection(contentID: "window-7")))])
    }

    /// The toolbar's in-call item follows the call: "Join" with `phone.fill` while Alice's call rings for the user, and
    /// pressing it answers through the production registry; "Connecting…" until ICE connects; then the duration on the
    /// scene's clock, ticking each second with no new snapshot; and gone the moment the call ends while the ended window
    /// stays.
    @Test func inCallItemFollowsTheCall() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let toolbar = open.window.toolbar
        let button = toolbar.inCallButton

        // Act
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { button.content?.label == .join && toolbar.currentIdentifiers.contains(MainToolbar.inCall) }
        let join = (title: button.content?.title, symbol: button.content?.symbol, tip: button.toolTip)
        button.performClick(nil)
        await open.scene.settle { button.content?.label == .connecting }
        let connecting = button.content?.title
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await calls.registry.deliver(.connection(.connected), from: session)
        await open.scene.settle { button.content?.label == .duration(.zero) }
        await open.scene.time.advance(by: .seconds(1))
        let second = button.content?.title
        await open.scene.time.advance(by: .seconds(4))
        let fiveSeconds = (title: button.content?.title, shown: toolbar.currentIdentifiers.contains(MainToolbar.inCall))
        await calls.registry.hangUp(in: room)
        await open.scene.settle { !toolbar.currentIdentifiers.contains(MainToolbar.inCall) }
        let endedWindow = calls.coordinator.window(for: room)?.callViewController.content.layout
        await open.close()

        // Assert
        #expect(join.title == "Join" && join.symbol == .phoneFill)
        #expect(join.tip == "Answer the Call from \u{2068}\(AppScene.alice.rawValue)\u{2069}")
        #expect(connecting == "Connecting\u{2026}")
        #expect(second == "0:01")
        #expect(fiveSeconds.title == "0:05" && fiveSeconds.shown)
        #expect(endedWindow == .ended)
    }

    /// Closing the call window shows the call capsule over the card, 16 pt from its trailing edge and 8 pt above the
    /// composer, with 44 pt kept free under the newest message; the call goes on. Its mute sets the microphone the
    /// window shows, its avatar brings the window back and takes the capsule away; minimising the window shows it again,
    /// and its End ends the call.
    @Test func callCapsuleShowsWhileTheCallWindowIsHidden() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let pane = open.window.pane
        open.session.open(room, origin: .keyboard)
        try await Self.connect(in: open)
        await open.scene.settle { calls.coordinator.window(for: room) != nil }
        let whileShown = pane.callCapsule == nil

        // Act
        calls.coordinator.window(for: room)?.close()
        await open.scene.settle { pane.callCapsule != nil }
        let capsule = pane.callCapsule
        pane.view.layoutSubtreeIfNeeded()
        let placed = (
            frame: capsule?.frame ?? .zero, bounds: pane.view.bounds, inset: pane.timeline.bottomInset, composerTop: pane.composerSurface.frame.maxY)
        let goesOn = calls.live[room] != nil
        capsule?.muteButton.performClick(nil)
        await open.scene.settle { calls.coordinator.capsule?.microphone == .muted }
        capsule?.avatarButton.performClick(nil)
        await open.scene.settle { pane.callCapsule == nil }
        let back = (window: calls.coordinator.window(for: room) != nil, inset: pane.timeline.bottomInset)
        let microphone = calls.coordinator.window(for: room)?.callViewController.content.facts.microphone
        calls.coordinator.window(for: room)?.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        await open.scene.settle { pane.callCapsule != nil }
        pane.callCapsule?.endButton.performClick(nil)
        await open.scene.settle { calls.live[room] == nil && pane.callCapsule == nil }
        await open.close()

        // Assert
        #expect(whileShown)
        #expect(placed.frame.maxX == placed.bounds.maxX - 16)
        #expect(placed.composerTop > 0)
        #expect(placed.frame.minY == placed.composerTop + 8)
        #expect(placed.frame.height == 36)
        #expect(placed.inset == 44)
        #expect(goesOn)
        #expect(back.window && back.inset == 0)
        #expect(microphone == .muted)
    }

    /// While Fabric is active, a ring's mirror is placed over this window at the foot of the list pane: 8 pt after the
    /// rail (x 80) and 8 pt above the list pane's bottom edge, as a panel the main window hosts.
    @Test func ringMirrorSitsAtTheFootOfTheListPane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let window = try #require(open.window.window)

        // Act
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let panel = try #require(calls.coordinator.ringPanel(for: room))
        let origin = window.convertPoint(fromScreen: panel.panel.frame.origin)
        let list = open.window.shell.split.view.convert(open.window.shell.split.view.bounds, to: nil)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(panel.host === window)
        #expect(origin.x == 80)
        #expect(origin.y == list.minY + 8)
        #expect(panel.panel.frame.size == RingMirrorView.size)
    }

    /// Where the room's power levels refuse the user `m.call.answer`, the shown conversation's header does not offer Join
    /// for Alice's ringing call, as the ring mirror draws Decline alone: the ready button with both segments disabled,
    /// or no button where the levels refuse the invite too; the toolbar shows no in-call item.
    @Test(arguments: [AnswerRefusingRoom.answerOnly, .answerAndInvite])
    func headerJoinFollowsTheAnsweringFact(_ refusing: AnswerRefusingRoom) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [refusing.levels]])
        let calls = open.session.calls
        let room = open.rooms[0]
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.header.content?.conversation != nil }

        // Act
        await calls.registry.receive(try Self.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil && open.window.header.content?.call != .menu(.enabled) }
        let header = open.window.header.content?.call
        let rules = open.window.menuRules.callItem
        let item = open.window.toolbar.currentIdentifiers.contains(MainToolbar.inCall)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(header == refusing.button)
        #expect(rules == refusing.button)
        #expect(!item)
    }

    /// Alice's version 1 voice call in the first room reaches the account's registry, the account answers it without a
    /// microphone, the answer goes out once gathering completes and ICE connects.
    private static func connect(in open: OpenWindow) async throws {
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.receive(try aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await calls.registry.answer(in: room, capture: CapturePlan(audio: .receiveOnly, video: .none))
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await calls.registry.deliver(.connection(.connected), from: session)
    }

    /// Alice's version 1 voice invite for the account, describing her one `m.usermedia` stream, so every negotiated
    /// control is offered once the call connects.
    private static func aliceInvite() throws -> CallSignal {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: try CallID("shell-call"), sender: CallParty(user: AppScene.alice, party: try CallPartyID("alicedev")),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .user(AppScene.me), media: offer.offeredMedia, streams: streams)))
    }
}

/// A two-member room whose power levels refuse the user `m.call.answer`.
enum AnswerRefusingRoom: String, Sendable, CustomTestStringConvertible {
    /// Only `m.call.answer` is above the user's level: a call could still be placed.
    case answerOnly
    /// `m.call.answer` and `m.call.invite` are above the user's level.
    case answerAndInvite

    /// The room's power levels, Alice at 100.
    var levels: SceneState {
        let events =
            switch self {
            case .answerOnly: #""m.call.answer":50"#
            case .answerAndInvite: #""m.call.answer":50,"m.call.invite":50"#
            }
        return SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{\#(events)}}"#)
    }

    /// The header's call button while the call rings.
    var button: CallToolbarItem {
        switch self {
        case .answerOnly: .menu(.disabled)
        case .answerAndInvite: .hidden
        }
    }

    /// The case's name in the test report.
    var testDescription: String { rawValue }
}
