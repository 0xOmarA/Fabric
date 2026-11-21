import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// Which call surfaces are on screen and what each one does (ES 1.6.7): the call window for a call that holds
/// the device's attention, and the silent in-app ring mirror while the app is frontmost.
@MainActor
@Suite
struct CallSurfaceTests {
    /// A coordinator over recording doubles with surfaces held off screen.
    private func makeCoordinator(app: AppActivity) -> CoordinatorFixture {
        let actions = RecordingActions()
        let activity = ManualActivity(app)
        let dependencies = CallSurfaceDependencies(
            actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(),
            labels: UserIdLabels(), activity: activity, display: .held)
        return CoordinatorFixture(coordinator: CallSurfaceCoordinator(dependencies), actions: actions, activity: activity)
    }

    /// A ringing call is mirrored in the ring mirror only while the app is active, alone or during another call; and a
    /// call that ends leaves its window until it is closed. The plan is a value, so the test runs off the main actor.
    @Test nonisolated func ringMirrorAppearsOnlyWhileTheAppIsActiveAlsoDuringACall() throws {
        // Arrange
        let ringing = CallFacts.test(.incoming, room: "ringing", session: nil)
        let inCall = CallFacts.test(.connected(.good), room: "active")
        let ended = CallFacts.test(.ended(.remoteHangup(.leftRoom)), room: "over")

        // Act
        let activeAlone = CallSurfacePlan(sessions: [ringing], retained: [], hidden: [], app: .active)
        let inactiveAlone = CallSurfacePlan(sessions: [ringing], retained: [], hidden: [], app: .inactive)
        let duringCall = CallSurfacePlan(sessions: [ringing, inCall], retained: [], hidden: [], app: .active)
        let duringCallInactive = CallSurfacePlan(sessions: [ringing, inCall], retained: [], hidden: [], app: .inactive)
        let closedWindow = CallSurfacePlan(sessions: [ringing, inCall], retained: [], hidden: [inCall.room], app: .active)
        let endedKept = CallSurfacePlan(sessions: [ended], retained: [ended.room], hidden: [], app: .active)
        let endedClosed = CallSurfacePlan(sessions: [ended], retained: [], hidden: [], app: .active)

        // Assert
        #expect(activeAlone.rings == [ringing.room] && activeAlone.windows.isEmpty)
        #expect(inactiveAlone.rings.isEmpty && inactiveAlone.windows.isEmpty)
        #expect(duringCall.windows == [inCall.room] && duringCall.rings == [ringing.room])
        #expect(duringCallInactive.windows == [inCall.room] && duringCallInactive.rings.isEmpty)
        #expect(closedWindow.windows.isEmpty && closedWindow.rings == [ringing.room])
        #expect(endedKept.windows == [ended.room])
        #expect(endedClosed.windows.isEmpty)
    }

    /// A ring that arrives while another application is in front is mirrored the moment the app becomes active, and
    /// the mirror's buttons read Slack's "Not Now" and "Join" (`huddles/049`) and ask for the decline and the answer in the
    /// ringing room.
    @Test func ringArrivingInTheBackgroundIsMirroredOnActivationAndItsButtonsAct() async throws {
        // Arrange
        let fixture = makeCoordinator(app: .inactive)
        let ringing = CallFacts.test(.incoming, media: .voice, room: "ringing", session: nil)
        fixture.coordinator.apply(ringing)
        fixture.coordinator.update(CallRoomFacts(peerName: nil, placing: true, answering: true, account: nil), for: ringing.room)
        let before = fixture.coordinator.ringRooms

        // Act
        fixture.activity.set(.active)
        let panel = fixture.coordinator.ringPanel(for: ringing.room)
        let decline = try #require(panel?.row.button(for: .decline))
        let answer = try #require(panel?.row.button(for: .answer))
        let readings = [decline, answer].map(ControlReading.init(reading:))
        decline.performClick(nil)
        answer.performClick(nil)
        let requests = await fixture.actions.next(2)

        // Assert
        #expect(before.isEmpty)
        #expect(fixture.coordinator.ringRooms == [ringing.room])
        #expect(panel?.row.text == "Voice call from \u{2068}@alice:example.org\u{2069}")
        #expect(
            readings == [
                ControlReading(identifier: "decline", label: "Not Now", role: .button, enabled: true, tooltip: "Not Now"),
                ControlReading(identifier: "answer", label: "Join", role: .button, enabled: true, tooltip: "Join"),
            ])
        #expect(requests == [.decline(ringing.room), .answer(ringing.room)])
    }

    /// Two simultaneous invitations keep separate frames and the preferred room can take the normal anchor.
    @Test func simultaneousRingsShareOneOrderedStack() throws {
        // Arrange
        let fixture = makeCoordinator(app: .active)
        let first = CallFacts.test(.incoming, room: "a", session: nil)
        let second = CallFacts.test(.incoming, room: "b", session: nil)
        let shell = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled], backing: .buffered, defer: true)
        shell.isReleasedWhenClosed = false
        defer { shell.close() }
        let origin = CGPoint(x: 80, y: 20)
        fixture.coordinator.ringAnchor = { .window(shell, origin: origin) }

        // Act
        fixture.coordinator.apply(first)
        fixture.coordinator.apply(second)
        let firstPanel = try #require(fixture.coordinator.ringPanel(for: first.room)?.panel)
        let secondPanel = try #require(fixture.coordinator.ringPanel(for: second.room)?.panel)
        let normal = (firstPanel.frame, secondPanel.frame)
        let slots = fixture.coordinator.placeRings(preferredRoom: second.room)
        let prioritised = (firstPanel.frame, secondPanel.frame)
        fixture.coordinator.shutDown()

        // Assert
        #expect(normal.0.origin == shell.convertPoint(toScreen: origin))
        #expect(normal.1.minY - normal.0.maxY == 8)
        #expect(!normal.0.intersects(normal.1))
        #expect(prioritised.1 == normal.0 && prioritised.0 == normal.1)
        #expect(slots == 2)
    }

    /// A ring that is answered leaves no panel behind and the answered call gets its window; the end of a call
    /// that never had a window leaves no surface at all.
    @Test func ringPanelLeavesWhenTheCallIsAnsweredOrEnds() throws {
        // Arrange
        let fixture = makeCoordinator(app: .active)
        let ringing = CallFacts.test(.incoming, room: "ringing", session: nil)
        fixture.coordinator.apply(ringing)
        let shown = fixture.coordinator.ringRooms

        // Act
        fixture.coordinator.apply(CallFacts.test(.answering, room: "ringing", session: nil))
        let afterAnswer = fixture.coordinator.ringRooms
        let windowsAfterAnswer = fixture.coordinator.windowRooms
        fixture.coordinator.apply(CallFacts.test(.ended(.declined), room: "other", session: nil))

        // Assert
        #expect(shown == [ringing.room])
        #expect(afterAnswer.isEmpty)
        #expect(windowsAfterAnswer == [ringing.room])
        #expect(fixture.coordinator.windowRooms == [ringing.room])
    }

    /// While a call is in progress a second invite rings in the ring mirror with its own Accept and Decline, beside
    /// the call's window; when the call ends its window stays open with the reason and the invite still rings.
    @Test func secondInviteDuringACallRingsInTheRingMirror() async throws {
        // Arrange
        let fixture = makeCoordinator(app: .active)
        let inCall = CallFacts.test(.connected(.good), room: "active")
        let waiting = CallFacts.test(.incoming, media: .voice, room: "waiting", session: nil)

        // Act
        fixture.coordinator.apply(inCall)
        fixture.coordinator.apply(waiting)
        let pending = fixture.coordinator.ringPanel(for: waiting.room)?.row.button(for: .answer)
        fixture.coordinator.update(CallRoomFacts(peerName: nil, placing: true, answering: true, account: nil), for: waiting.room)
        let mirror = fixture.coordinator.ringPanel(for: waiting.room)?.row
        let accept = mirror?.button(for: .answer)
        accept?.performClick(nil)
        let requests = accept == nil ? [] : await fixture.actions.next(1)
        let ringsWhileInCall = fixture.coordinator.ringRooms
        let windowsWhileInCall = fixture.coordinator.windowRooms
        fixture.coordinator.apply(CallFacts.test(.ended(.localHangup), room: "active"))

        // Assert
        #expect(windowsWhileInCall == [inCall.room])
        #expect(ringsWhileInCall == [waiting.room])
        #expect(pending == nil)
        #expect(fixture.coordinator.ringRooms == [waiting.room])
        #expect(mirror?.text == "Voice call from \u{2068}@alice:example.org\u{2069}")
        #expect(requests == [.answer(waiting.room)])
        #expect(fixture.coordinator.window(for: inCall.room)?.callViewController.statusText == "Call ended")
    }

    /// Closing the window of a call in progress hides it without touching the call, a closed call window comes
    /// back through `reopen`, and closing the window of an ended call forgets the call.
    @Test func closingTheWindowNeverEndsTheCallAndReopeningShowsItAgain() async throws {
        // Arrange
        let fixture = makeCoordinator(app: .active)
        let inCall = CallFacts.test(.connected(.good), room: "active")
        fixture.coordinator.apply(inCall)

        // Act
        fixture.coordinator.window(for: inCall.room)?.close()
        let afterClose = fixture.coordinator.windowRooms
        fixture.coordinator.reopen(inCall.room)
        let afterReopen = fixture.coordinator.windowRooms
        fixture.coordinator.apply(CallFacts.test(.ended(.remoteHangup(.leftRoom)), room: "active"))
        fixture.coordinator.window(for: inCall.room)?.close()

        // Assert
        #expect(afterClose.isEmpty)
        #expect(afterReopen == [inCall.room])
        #expect(fixture.coordinator.windowRooms.isEmpty)
    }
}

/// A coordinator and the doubles it was built over.
@MainActor
struct CoordinatorFixture {
    /// The coordinator under test.
    let coordinator: CallSurfaceCoordinator
    /// The recorded requests.
    let actions: RecordingActions
    /// The app's activity, flipped by the test.
    let activity: ManualActivity
}
