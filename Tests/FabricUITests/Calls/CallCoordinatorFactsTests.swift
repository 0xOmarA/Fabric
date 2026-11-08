import AppKit
import FabricCore
import FabricProtocol
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// What the coordinator hands its surfaces beyond the session's facts (DESIGN.md 3.25.3, 3.25.4): the room's facts the
/// app reads (the peer's name, Accept, Call Back, the account on the mirror), the ring's kind from the invite, the name
/// capsule's press, the duration on the coordinator's clock, and where each call window opens and comes back.
@MainActor
@Suite struct CallCoordinatorFactsTests {
    /// A coordinator over recording doubles with surfaces held off screen; it waits for each room's facts when `waits`.
    private func makeCoordinator(waits: Bool = false, clock: OpenedClock? = nil) -> (CallSurfaceCoordinator, RecordingActions) {
        let actions = RecordingActions()
        let dependencies = CallSurfaceDependencies(
            actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(),
            labels: UserIdLabels(), activity: ManualActivity(.active), display: .held, clock: clock, waitsForRoomFacts: waits)
        return (CallSurfaceCoordinator(dependencies), actions)
    }

    /// A coordinator that waits for the room's facts shows no mirror before them; then the mirror names the peer from
    /// them, ends its kind line with the account and draws Decline alone where the room refuses the answer; a power
    /// change adds Accept to the same panel with no new ring. The call's window is titled with the peer's name, and once
    /// the call ends its Call Back follows the placing fact in place.
    @Test func surfacesFollowTheRoomsFactsInPlace() throws {
        // Arrange
        let (coordinator, _) = makeCoordinator(waits: true)
        let room = CallIDs.room("facts")
        let refusing = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: false, account: UserText("Noor Haddad"))
        let answering = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: true, account: UserText("Noor Haddad"))
        let notPlacing = CallRoomFacts(peerName: UserText("Ava Chen"), placing: false, answering: true, account: UserText("Noor Haddad"))

        // Act
        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "facts", session: nil))
        let beforeFacts = coordinator.ringRooms
        coordinator.update(refusing, for: room)
        let panel = coordinator.ringPanel(for: room)
        let refused = (name: panel?.row.nameLabel.stringValue, kind: panel?.row.kindLabel.stringValue, accept: panel?.row.button(for: .answer))
        coordinator.update(answering, for: room)
        let samePanel = coordinator.ringPanel(for: room) === panel
        let allowed = panel?.row.button(for: .answer)
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "facts"))
        let title = coordinator.window(for: room)?.window?.title
        coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice, room: "facts"))
        let ended = coordinator.window(for: room)?.callViewController
        let offered = ended?.content.endedActions.map(\.control)
        coordinator.update(notPlacing, for: room)
        let withdrawn = ended?.content.endedActions.map(\.control)

        // Assert
        #expect(beforeFacts.isEmpty)
        #expect(refused.name == "Ava Chen")
        #expect(refused.kind == "Voice Call \u{00B7} Noor Haddad")
        #expect(refused.accept == nil)
        #expect(samePanel)
        #expect(allowed != nil)
        #expect(title == "Call with \u{2068}Ava Chen\u{2069}")
        #expect(offered == [.close, .callBack])
        #expect(withdrawn == [.close])
        #expect(ended?.button(for: .callBack)?.isHidden == true)
    }

    /// An invite placed by sharing the peer's screen rings as "Screen Sharing" with `phone.fill` on Accept, read from
    /// the registry's own snapshot of the invite.
    @Test func inviteAPeerPlacedBySharingRingsAsScreenSharing() async throws {
        // Arrange
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: ScriptedEngine(), sender: SilentSender(), iceServers: NoIceServers(),
            time: ManualTimeSource().timeSource)
        let room = CallIDs.room("shared")
        let (coordinator, _) = makeCoordinator()
        await registry.receive(Self.sharedScreenInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        let snapshot = await registry.sessions().first { $0.call.room == room }

        // Act
        if let snapshot {
            coordinator.apply(snapshot)
        }
        let row = coordinator.ringPanel(for: room)?.row
        await registry.hangUp(in: room)

        // Assert
        #expect(snapshot.map { CallMediaFacts($0.phase).ringsBySharing } == true)
        #expect(row?.kindLabel.stringValue == "Screen Sharing")
        #expect(row?.content.kind.acceptSymbol == .phoneFill)
        #expect(row?.text == "Screen sharing from \u{2068}@alice:example.org\u{2069}")
    }

    /// The name capsule of a window the coordinator built asks for the conversation through the press the app handed
    /// the coordinator after it was built, not the default it started with.
    @Test func nameCapsuleAsksForTheConversationTheAppHandedTheCoordinator() throws {
        // Arrange
        let (coordinator, _) = makeCoordinator()
        var opened: [RoomId] = []
        let facts = CallFacts.test(.connected(.good), room: "capsule")
        coordinator.apply(facts)
        coordinator.showConversation = { opened.append($0) }
        let controller = try #require(coordinator.window(for: facts.room)?.callViewController)
        controller.loadViewIfNeeded()
        let capsule = try #require(CallWindowLookTests.button(identified: "nameCapsule", in: controller.view))

        // Act
        capsule.performClick(nil)

        // Assert
        #expect(opened == [facts.room])
    }

    /// The window's duration counts from when the call connected on the coordinator's clock, keeps counting through a
    /// reconnection, and starts again for a call that connects anew.
    @Test func durationCountsFromTheConnectionOnTheCoordinatorsClock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let (coordinator, _) = makeCoordinator(clock: OpenedClock.continuous(of: time.timeSource))
        let room = CallIDs.room("duration")

        // Act
        coordinator.apply(CallFacts.test(.connecting, media: .voice, room: "duration"))
        await time.advance(by: .seconds(20))
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        await time.advance(by: .seconds(65))
        coordinator.apply(CallFacts.test(.reconnecting(.good), media: .voice, room: "duration"))
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        let counted = coordinator.window(for: room)?.callViewController.statusText
        coordinator.apply(CallFacts.test(.connecting, media: .voice, room: "duration"))
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        let restarted = coordinator.window(for: room)?.callViewController.statusText

        // Assert
        #expect(coordinator.connectedFor(in: room) == .zero)
        #expect(counted == "1:05")
        #expect(restarted == "0:00")
    }

    /// The first video window opens centred on the main window's screen, the first audio window at the top trailing
    /// corner of its visible frame 16 pt in, both inside the visible frame, so nothing lies under the Dock; each comes
    /// back where the user left the last window of its layout.
    @Test func callWindowsOpenOnTheMainWindowsScreenAndComeBackWhereTheyWereLeft() throws {
        // Arrange
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 795)
        let placement = CallWindowPlacement(frames: MemoryCallWindowFrames(), screen: { visible })
        let moved = CGRect(x: 120, y: 200, width: 800, height: 500)

        // Act
        let video = Self.window(.video, placement: placement)
        let audio = Self.window(.voice, placement: placement)
        let firstVideo = video.window?.frame
        let firstAudio = audio.window?.frame
        video.window?.setFrame(moved, display: false)
        video.close()
        audio.close()
        let reopenedVideo = Self.window(.video, placement: placement).window?.frame
        let reopenedAudio = Self.window(.voice, placement: placement).window?.frame

        // Assert
        #expect(firstVideo == CGRect(x: 240, y: 178, width: 960, height: 600))
        #expect(firstAudio == CGRect(x: 1064, y: 559, width: 360, height: 300))
        #expect(firstVideo.map(visible.contains) == true && firstAudio.map(visible.contains) == true)
        #expect(reopenedVideo == moved)
        #expect(reopenedAudio == firstAudio)
    }

    /// A call window of `media`, connected, placed by `placement`.
    private static func window(_ media: FabricVoIP.CallMedia, placement: CallWindowPlacement) -> CallWindowController {
        let content = CallWindowContent(.test(.connected(.good), media: media))
        let controller = CallViewController(
            content: content, actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
        return CallWindowController(room: content.facts.room, callViewController: controller, placement: placement) { _ in }
    }

    /// Alice's invite placed by sharing her screen: one `m.screenshare` stream holding her microphone and screen.
    private static func sharedScreenInvite() -> CallSignal {
        let sdp =
            "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:1\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-screen"), purpose: .screenShare, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: CallIDs.call("shared-call"), sender: CallParty(user: CallIDs.user("alice"), party: try? CallPartyID("ALICEPARTY")),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .anyMember, media: offer.offeredMedia, streams: streams)))
    }
}
