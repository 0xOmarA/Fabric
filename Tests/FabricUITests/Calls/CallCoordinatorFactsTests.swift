import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing

@testable import FabricUI

/// What the coordinator hands its surfaces beyond the session's facts (DESIGN.md 3.25.3, 3.25.4): the room's facts the
/// app reads (the peer's name, Accept, Call Back, the account on the mirror), the ring's kind from the invite, the name
/// capsule's press, the duration on the coordinator's clock, and where each call window opens and comes back.
@MainActor
@Suite struct CallCoordinatorFactsTests {
    /// A coordinator over recording doubles with surfaces held off screen; it waits for each room's facts when `waits`.
    /// Its windows open on the display `runScreen` asks for: by default none, whatever the run's own environment says.
    private func makeCoordinator(
        waits: Bool = false, time: TimeSource? = nil, runScreen: WindowScreenPlacement = WindowScreenPlacement(environment: [:], screens: { [] })
    ) -> (CallSurfaceCoordinator, RecordingActions) {
        let actions = RecordingActions()
        let dependencies = CallSurfaceDependencies(
            actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(),
            labels: UserIdLabels(), activity: ManualActivity(.active), display: .held, time: time, waitsForRoomFacts: waits, runScreen: runScreen)
        return (CallSurfaceCoordinator(dependencies), actions)
    }

    @Test func aHiddenCallCanStopSharingWithoutBringingBackTheWindow() async throws {
        let (coordinator, actions) = makeCoordinator()
        let facts = CallFacts.test(.connected(.good), microphone: .muted, streams: CallMediaFacts(sharing: true, cameraTrack: true))
        coordinator.apply(facts)
        try #require(coordinator.window(for: facts.room)).close()
        let content = try #require(coordinator.capsule)
        let bar = CallCapsuleView(content: content, onPress: coordinator.capsulePressed)
        bar.setFrameSize(CGSize(width: 470, height: CallCapsuleView.height))
        bar.layoutSubtreeIfNeeded()
        #expect(bar.status.stringValue == "Mic muted · Camera on")
        #expect(!bar.stopButton.isHidden && bar.stopButton.isEnabled)
        #expect(bar.status.frame.maxX < bar.stopButton.frame.minX)
        bar.show(try #require(coordinator.dockedCall(showPeer: false)))
        bar.layoutSubtreeIfNeeded()
        #expect(bar.title.stringValue == "Call on another account")
        #expect(bar.title.fittingSize.width <= bar.title.frame.width)
        #expect(bar.status.fittingSize.width <= bar.status.frame.width)
        let leave = bar.endButton.frame
        bar.stopButton.performClick(nil)
        let received = await actions.next(1)
        #expect(received == [.setSharing(false, facts.room)])

        coordinator.apply(.test(.connected(.good), media: .voice))
        bar.show(try #require(coordinator.capsule))
        bar.layoutSubtreeIfNeeded()
        #expect(bar.stopButton.isHidden && !bar.stopButton.isEnabled)
        #expect(bar.status.stringValue == "Mic on")
        #expect(bar.endButton.frame == leave)
        #expect(coordinator.window(for: facts.room) == nil)
    }

    /// A coordinator that waits for the room's facts shows no mirror before them; then the mirror names the peer from
    /// them, ends its kind line with the account and draws Decline alone where the room refuses the answer; a power
    /// change adds Accept to the same panel with no new ring. The call's window is titled with the peer's name, and once
    /// the call ends its Call Back follows the placing fact in place.
    @Test func surfacesFollowTheRoomsFactsInPlace() throws {
        let (coordinator, _) = makeCoordinator(waits: true)
        let room = CallIDs.room("facts")
        let refusing = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: false, account: UserText("Noor Haddad"))
        let answering = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: true, account: UserText("Noor Haddad"))
        let notPlacing = CallRoomFacts(peerName: UserText("Ava Chen"), placing: false, answering: true, account: UserText("Noor Haddad"))

        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "facts", session: nil))
        let beforeFacts = coordinator.ringRooms
        coordinator.update(refusing, for: room)
        let panel = coordinator.ringPanel(for: room)
        let refused = (sentence: panel?.row.sentence.stringValue, accept: panel?.row.button(for: .answer))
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

        #expect(beforeFacts.isEmpty)
        #expect(refused.sentence == "Ava Chen\n@alice:example.org\nVoice Call · Noor Haddad\nYou don’t have permission to join.")
        #expect(refused.accept == nil)
        #expect(samePanel)
        #expect(allowed != nil)
        #expect(title == "Call with \u{2068}Ava Chen\u{2069}")
        #expect(offered == [.close, .callBack])
        #expect(withdrawn == [.close])
        #expect(ended?.button(for: .callBack)?.isHidden == true)
    }

    /// An invite placed by sharing the peer's screen rings as an invitation to see their screen, read from the
    /// registry's own snapshot of the invite.
    @Test func inviteAPeerPlacedBySharingRingsAsScreenSharing() async throws {
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: ScriptedEngine(), sender: SilentSender(), iceServers: NoIceServers(),
            time: ManualTimeSource().timeSource)
        let room = CallIDs.room("shared")
        let (coordinator, _) = makeCoordinator()
        await registry.receive(Self.sharedScreenInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        let snapshot = await registry.sessions().first { $0.call.room == room }

        if let snapshot {
            coordinator.apply(snapshot)
        }
        let row = coordinator.ringPanel(for: room)?.row
        await registry.hangUp(in: room)

        #expect(snapshot.map { CallMediaFacts($0.phase).ringsBySharing } == true)
        #expect(row?.sentence.stringValue.contains("\nScreen Sharing") == true)
        #expect(row?.content.kind == .screenSharing)
        #expect(row?.text == "Screen sharing from \u{2068}@alice:example.org\u{2069} · Checking permission to join…")
    }

    /// The name capsule of a window the coordinator built asks for the conversation through the press the app handed
    /// the coordinator after it was built, not the default it started with.
    @Test func nameCapsuleAsksForTheConversationTheAppHandedTheCoordinator() throws {
        let (coordinator, _) = makeCoordinator()
        var opened: [RoomId] = []
        let facts = CallFacts.test(.connected(.good), room: "capsule")
        coordinator.apply(facts)
        coordinator.showConversation = { opened.append($0) }
        let controller = try #require(coordinator.window(for: facts.room)?.callViewController)
        controller.loadViewIfNeeded()
        let capsule = try #require(CallWindowLookTests.button(identified: "nameCapsule", in: controller.view))

        capsule.performClick(nil)

        #expect(opened == [facts.room])
    }

    /// The window's duration counts from when the call connected on the coordinator's clock, is held while the call
    /// reconnects (the window says "Reconnecting…" and the in-call item keeps the duration it had), goes on from there
    /// once the connection is back, and starts again for a call that connects anew.
    @Test func durationCountsFromTheConnectionOnTheCoordinatorsClock() async throws {
        let time = ManualTimeSource()
        let (coordinator, _) = makeCoordinator(time: time.timeSource)
        let room = CallIDs.room("duration")

        coordinator.apply(CallFacts.test(.connecting, media: .voice, room: "duration"))
        await time.advance(by: .seconds(20))
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        await time.advance(by: .seconds(65))
        coordinator.apply(CallFacts.test(.reconnecting(.good), media: .voice, room: "duration"))
        await time.advance(by: .seconds(10))
        let reconnecting = (status: coordinator.window(for: room)?.callViewController.statusText, item: coordinator.inCallItem?.title)
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        let counted = coordinator.window(for: room)?.callViewController.statusText
        await time.advance(by: .seconds(1))
        let goesOn = coordinator.window(for: room)?.callViewController.statusText
        coordinator.apply(CallFacts.test(.connecting, media: .voice, room: "duration"))
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "duration"))
        let restarted = coordinator.window(for: room)?.callViewController.statusText

        #expect(coordinator.connectedFor(in: room) == .zero)
        #expect(reconnecting.status == "Reconnecting\u{2026}")
        #expect(reconnecting.item == "1:05")
        #expect(counted == "1:05")
        #expect(goesOn == "1:06")
        #expect(restarted == "0:00")
    }

    /// The status line and the in-call item count each second on their own while the call's facts stay the same: no
    /// new snapshot arrives between the clock's steps, yet the window and the item read the time since the connection.
    @Test func durationTicksEachSecondWhileTheFactsStayTheSame() async throws {
        let time = ManualTimeSource()
        let (coordinator, _) = makeCoordinator(time: time.timeSource)
        let room = CallIDs.room("ticking")
        var changes = 0
        coordinator.changed = { changes += 1 }
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "ticking"))
        await time.settle()
        let controller = try #require(coordinator.window(for: room)?.callViewController)
        let atConnection = controller.statusText
        changes = 0

        await time.advance(by: .seconds(1))
        let afterASecond = (status: controller.statusText, item: coordinator.inCallItem?.title)
        await time.advance(by: .seconds(60))
        let afterAMinute = (status: controller.statusText, item: coordinator.inCallItem?.title)

        #expect(atConnection == "0:00")
        #expect(afterASecond.status == "0:01" && afterASecond.item == "0:01")
        #expect(afterAMinute.status == "1:01" && afterAMinute.item == "1:01")
        #expect(changes == 61)
    }

    /// The in-call item follows each phase of the account's call: "Calling…" for a call ringing for the peer,
    /// "Connecting…" for a call being answered, the duration once connected, "On Hold" while held, "Join" for a call
    /// ringing for the user only where the room lets the user answer, and nothing once the call ends.
    @Test func inCallItemFollowsEachPhaseOfTheCall() async throws {
        let (coordinator, _) = makeCoordinator(waits: true)
        let room = CallIDs.room("item")
        let answering = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: true, account: nil)
        let refusing = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: false, account: nil)

        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "item"))
        let beforeFacts = coordinator.inCallItem
        coordinator.update(refusing, for: room)
        let refused = coordinator.inCallItem
        coordinator.update(answering, for: room)
        let join = coordinator.inCallItem
        coordinator.apply(CallFacts.test(.calling, media: .voice, room: "item"))
        let calling = coordinator.inCallItem
        coordinator.apply(CallFacts.test(.connecting, media: .video, room: "item"))
        let connecting = coordinator.inCallItem
        coordinator.apply(CallFacts.test(.connected(.good), media: .video, room: "item", streams: CallMediaFacts(hold: .remote, cameraTrack: true)))
        let held = coordinator.inCallItem
        coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .video, room: "item"))
        let ended = coordinator.inCallItem

        #expect(beforeFacts == nil)
        #expect(refused == nil)
        #expect(join?.title == "Join" && join?.label == .join && join?.peer == UserText("Ava Chen"))
        #expect(calling?.title == "Calling\u{2026}" && calling?.label == .calling)
        #expect(connecting?.title == "Connecting\u{2026}" && connecting?.label == .connecting)
        #expect(held?.title == "On Hold")
        #expect(ended == nil)
        #expect(coordinator.window(for: room) != nil)
    }

    /// The duration reads minutes and seconds under an hour, then hours, minutes and seconds.
    @Test(arguments: [(59, "0:59"), (60, "1:00"), (3_599, "59:59"), (3_600, "1:00:00")])
    func inCallItemDurationReadsMinutesThenHours(_ seconds: Int, _ text: String) {
        let item = InCallItemContent(room: CallIDs.room("long"), label: .duration(.seconds(seconds)), peer: UserText("Ava Chen"))

        let title = item.title

        #expect(title == text)
    }

    /// A room-facts reading that returns after its ring ended without a window is dropped: the room stays forgotten, so
    /// the next call there shows no mirror until its own reading, which the coordinator asks for as it starts following
    /// the call.
    @Test func lateFactsOfAForgottenRingAreDropped() throws {
        let (coordinator, _) = makeCoordinator(waits: true)
        let room = CallIDs.room("late")
        var asked: [RoomId] = []
        coordinator.needsRoomFacts = { asked.append($0) }
        let stale = CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: true, account: nil)
        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "late"))
        coordinator.update(stale, for: room)
        coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice, room: "late"))

        coordinator.update(stale, for: room)
        let kept = coordinator.roomFacts(of: room)
        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "late"))
        let ringingBeforeItsReading = coordinator.ringRooms

        #expect(kept == nil)
        #expect(ringingBeforeItsReading.isEmpty)
        #expect(asked == [room, room])
    }

    /// An ended window's Call Back is disabled with its reason while another call of the account rings, and enabled
    /// again once that call is gone, since the registry would refuse the call it places meanwhile.
    @Test func callBackWaitsWhileAnotherCallOfTheAccountRings() throws {
        let (coordinator, _) = makeCoordinator()
        let first = CallIDs.room("first")
        coordinator.apply(CallFacts.test(.connected(.good), media: .voice, room: "first"))
        coordinator.update(CallRoomFacts(peerName: nil, placing: true, answering: true, account: nil), for: first)
        coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice, room: "first"))
        let window = try #require(coordinator.window(for: first)?.callViewController)

        coordinator.apply(CallFacts.test(.incoming, media: .voice, room: "second"))
        let whileRinging = window.content.state(of: .callBack)
        let button = window.button(for: .callBack)?.isEnabled
        coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice, room: "second"))
        let afterwards = window.content.state(of: .callBack)

        #expect(whileRinging?.availability == .unavailable(.anotherCall))
        #expect(whileRinging?.help == "You're in another call")
        #expect(button == false)
        #expect(afterwards?.availability == .available)
    }

    /// The first video window opens centred on the main window's screen, the first audio window at the top trailing
    /// corner of its visible frame 16 pt in, both inside the visible frame, so nothing lies under the Dock; each comes
    /// back where the user left the last window of its layout.
    @Test func callWindowsOpenOnTheMainWindowsScreenAndComeBackWhereTheyWereLeft() throws {
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 795)
        let placement = CallWindowPlacement(
            frames: MemoryCallWindowFrames(), screen: { visible }, runScreen: WindowScreenPlacement(environment: [:], screens: { [] }))
        let moved = CGRect(x: 120, y: 200, width: 800, height: 500)

        let video = Self.window(.video, placement: placement)
        let audio = Self.window(.voice, placement: placement)
        let firstVideo = video.window?.frame
        let firstAudio = audio.window?.frame
        video.window?.setFrame(moved, display: false)
        video.close()
        audio.close()
        let reopenedVideo = Self.window(.video, placement: placement).window?.frame
        let reopenedAudio = Self.window(.voice, placement: placement).window?.frame

        #expect(firstVideo == CGRect(x: 240, y: 178, width: 960, height: 600))
        #expect(firstAudio == CGRect(x: 1036, y: 589, width: 388, height: 270))
        #expect(firstVideo.map(visible.contains) == true && firstAudio.map(visible.contains) == true)
        #expect(reopenedVideo == moved)
        #expect(reopenedAudio == firstAudio)
    }

    /// With no main window open and the run asking for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`) beside the
    /// external one, a ring mirror sits in the built-in display's bottom trailing corner 16 pt in, and the first video
    /// window opens centred in its visible frame: neither lands on the external display.
    @Test func callSurfacesWithoutAMainWindowOpenOnTheBuiltInDisplay() throws {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let (coordinator, _) = makeCoordinator(runScreen: runScreen)
        let visible = WindowScreenPlacementTests.builtin.visibleFrame

        coordinator.apply(CallFacts.test(.incoming, room: "ringing", session: nil))
        let mirror = try #require(coordinator.ringPanel(for: CallIDs.room("ringing"))?.panel.frame)
        coordinator.apply(CallFacts.test(.connected(.good), room: "video"))
        let window = try #require(coordinator.window(for: CallIDs.room("video"))?.window?.frame)

        #expect(mirror.size == RingInvitationMetrics.size)
        #expect(mirror.maxX == visible.maxX - RingInvitationMetrics.screenInset)
        #expect(mirror.minY == visible.minY + RingInvitationMetrics.screenInset)
        #expect(window == CGRect(x: 2836, y: 205, width: 960, height: 600))
        #expect(visible.contains(mirror) && visible.contains(window))
    }

    /// A call window whose layout's frame was last saved on the external display (by a run without
    /// `FABRIC_WINDOW_SCREEN=builtin`, or before the request existed) opens moved onto the built-in display, with its
    /// size, when the run asks for it: the video window and the audio window alike, before either is ever shown.
    @Test func callWindowsRestoredToFramesOnTheExternalDisplayOpenOnTheBuiltInOne() {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let frames = MemoryCallWindowFrames()
        frames.save(WindowScreenPlacementTests.window(CGRect(x: 800, y: 400, width: 960, height: 600)), as: .video)
        frames.save(WindowScreenPlacementTests.window(CGRect(x: 2156, y: 1129, width: 388, height: 270)), as: .audio)
        let placement = CallWindowPlacement(frames: frames, runScreen: runScreen)
        let visible = WindowScreenPlacementTests.builtin.visibleFrame

        let video = Self.window(.video, placement: placement).window?.frame
        let audio = Self.window(.voice, placement: placement).window?.frame

        #expect(video == CGRect(x: 2836, y: 202, width: 960, height: 600))
        #expect(audio == CGRect(x: 3676, y: 670, width: 388, height: 270))
        #expect(video.map(visible.contains) == true && audio.map(visible.contains) == true)
    }

    /// A call window the run's placement moved off the external display saves no frame: the moves AppKit reports (the
    /// placement's own, and any later one) and the close leave the frame the user left on the external display for the
    /// next run without the request.
    @Test func callWindowThePlacementMovedNeverSavesItsFrame() throws {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let frames = MemoryCallWindowFrames()
        let left = CGRect(x: 800, y: 400, width: 960, height: 600)
        frames.save(WindowScreenPlacementTests.window(left), as: .video)
        let placement = CallWindowPlacement(frames: frames, runScreen: runScreen)
        let controller = Self.window(.video, placement: placement)
        let panel = try #require(controller.window)

        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        panel.setFrameOrigin(CGPoint(x: 2900, y: 250))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))

        #expect(panel.frame.origin == CGPoint(x: 2900, y: 250))
        #expect(frames.frames[.video] == left)
    }

    /// While the run asks for the built-in display, a call window with no frame saved for its layout opens on a display
    /// the run chose (here the main window's, on the built-in display) and saves no frame: its moves and its close leave
    /// nothing saved, so the next run without the request opens it where the user's main window is.
    @Test func callWindowWithNoSavedFrameSavesNoneWhileTheRunAsksForTheBuiltInDisplay() throws {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let frames = MemoryCallWindowFrames()
        let placement = CallWindowPlacement(frames: frames, screen: { WindowScreenPlacementTests.builtin.visibleFrame }, runScreen: runScreen)
        let controller = Self.window(.video, placement: placement)
        let panel = try #require(controller.window)

        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))

        #expect(WindowScreenPlacementTests.builtin.visibleFrame.contains(panel.frame))
        #expect(frames.frames.isEmpty)
    }

    /// A call window with no frame saved for its layout whose main window still lies on the external display (shown
    /// before anything moved it) takes its first place through the placement: it opens on the built-in display, the
    /// video window and the audio window alike, never on the external one.
    @Test func callWindowFirstPlaceOnTheMainWindowsExternalDisplayGoesToTheBuiltInOne() throws {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let placement = CallWindowPlacement(
            frames: MemoryCallWindowFrames(), screen: { WindowScreenPlacementTests.external.visibleFrame }, runScreen: runScreen)

        let video = try #require(Self.window(.video, placement: placement).window?.frame)
        let audio = try #require(Self.window(.voice, placement: placement).window?.frame)

        #expect(WindowScreenPlacementTests.builtin.visibleFrame.contains(video), "\(video)")
        #expect(WindowScreenPlacementTests.builtin.visibleFrame.contains(audio), "\(audio)")
    }

    /// A call window on screen whose layout changes (the call gains video, then the user switches it to the small
    /// window) goes straight to its frame on the built-in display when the frame saved for the new layout lies on the
    /// external display: while it shows it is given no other frame, neither the saved one nor the small window's
    /// resize of it, so it never shows on the external display first.
    @Test func callWindowOnScreenGoesStraightToItsPlacedFrameWhenItsLayoutChanges() {
        let screens = [WindowScreenPlacementTests.external, WindowScreenPlacementTests.builtin]
        let runScreen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        let frames = MemoryCallWindowFrames()
        frames.save(WindowScreenPlacementTests.window(CGRect(x: 800, y: 400, width: 960, height: 600)), as: .video)
        frames.save(WindowScreenPlacementTests.window(CGRect(x: 2000, y: 1000, width: 420, height: 300)), as: .audio)
        let placement = CallWindowPlacement(frames: frames, runScreen: runScreen)
        let panel = FrameRecordingCallPanel(contentRect: CGRect(origin: .zero, size: CallWindowLayout.videoSize), styleMask: CallPanel.style, backing: .buffered, defer: true)
        let content = CallWindowContent(.test(.connected(.good), media: .voice))
        let view = CallViewController(
            content: content, actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
        let controller = CallWindowController(room: content.facts.room, callViewController: view, placement: placement, panel: panel) { _ in }
        panel.shows = true

        controller.apply(CallWindowContent(.test(.connected(.good), media: .video)))
        view.toggleSize()

        #expect(panel.framesWhileShown == [CGRect(x: 2836, y: 202, width: 960, height: 600), CGRect(x: 3595, y: 617, width: 388, height: 270)])
        #expect(panel.framesWhileShown.allSatisfy(WindowScreenPlacementTests.builtin.visibleFrame.contains))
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

/// A call panel that says it is on screen once `shows` is set, without ever reaching it, and records every frame it is
/// given from then on, the way it would show each of them.
final class FrameRecordingCallPanel: CallPanel {
    /// Whether the panel stands for one on screen.
    var shows = false
    /// The frames it was given while it showed, oldest first.
    private(set) var framesWhileShown: [CGRect] = []

    /// On screen once `shows` is set.
    override var isVisible: Bool {
        shows
    }

    /// Records the frame while the panel shows, then takes it without drawing.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if shows {
            framesWhileShown.append(frameRect)
        }
        super.setFrame(frameRect, display: false)
    }

    /// Records the frame the new origin gives while the panel shows, then takes it.
    override func setFrameOrigin(_ point: NSPoint) {
        if shows {
            framesWhileShown.append(CGRect(origin: point, size: frame.size))
        }
        super.setFrameOrigin(point)
    }
}
