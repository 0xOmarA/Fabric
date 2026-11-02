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

    /// A ringing call is mirrored in its own panel only while the app is active; during a call it becomes an entry
    /// of the call window instead, in any app state; and a call that ends leaves its window until it is closed. The plan
    /// is a value, so the test runs off the main actor.
    @Test nonisolated func ringMirrorAppearsOnlyWhileTheAppIsActiveAndFoldsIntoAnOpenCall() throws {
        // Arrange
        let ringing = CallFacts.test(.incoming, room: "ringing", session: nil)
        let inCall = CallFacts.test(.connected(.good), room: "active")
        let ended = CallFacts.test(.ended(.remoteHangup(.leftRoom)), room: "over")

        // Act
        let activeAlone = CallSurfacePlan(sessions: [ringing], retained: [], hidden: [], app: .active)
        let inactiveAlone = CallSurfacePlan(sessions: [ringing], retained: [], hidden: [], app: .inactive)
        let duringCall = CallSurfacePlan(sessions: [ringing, inCall], retained: [], hidden: [], app: .inactive)
        let closedWindow = CallSurfacePlan(sessions: [ringing, inCall], retained: [], hidden: [inCall.room], app: .active)
        let endedKept = CallSurfacePlan(sessions: [ended], retained: [ended.room], hidden: [], app: .active)
        let endedClosed = CallSurfacePlan(sessions: [ended], retained: [], hidden: [], app: .active)

        // Assert
        #expect(activeAlone.rings == [ringing.room] && activeAlone.windows.isEmpty && activeAlone.waiting.isEmpty)
        #expect(inactiveAlone.rings.isEmpty && inactiveAlone.waiting.isEmpty && inactiveAlone.windows.isEmpty)
        #expect(duringCall.windows == [inCall.room] && duringCall.waiting == [ringing.room] && duringCall.rings.isEmpty)
        #expect(closedWindow.windows.isEmpty && closedWindow.rings == [ringing.room] && closedWindow.waiting.isEmpty)
        #expect(endedKept.windows == [ended.room])
        #expect(endedClosed.windows.isEmpty)
    }

    /// A ring that arrives while another application is in front is mirrored the moment the app becomes active, and
    /// the panel's Answer and Decline buttons are labelled and ask for those two requests in the ringing room.
    @Test func ringArrivingInTheBackgroundIsMirroredOnActivationAndItsButtonsAct() async throws {
        // Arrange
        let fixture = makeCoordinator(app: .inactive)
        let ringing = CallFacts.test(.incoming, media: .voice, room: "ringing", session: nil)
        fixture.coordinator.apply(ringing)
        let before = fixture.coordinator.ringRooms

        // Act
        fixture.activity.set(.active)
        let panel = fixture.coordinator.ringPanel(for: ringing.room)
        let readings = [panel?.row.button(for: .decline), panel?.row.button(for: .answer)].map(ControlReading.init(reading:))
        panel?.row.button(for: .decline)?.performClick(nil)
        panel?.row.button(for: .answer)?.performClick(nil)
        let requests = await fixture.actions.next(2)

        // Assert
        #expect(before.isEmpty)
        #expect(fixture.coordinator.ringRooms == [ringing.room])
        #expect(panel?.row.text == "\u{2068}@alice:example.org\u{2069} is calling")
        #expect(
            readings == [
                ControlReading(identifier: "decline", label: "Decline", role: .button, enabled: true, tooltip: "Decline"),
                ControlReading(identifier: "answer", label: "Answer", role: .button, enabled: true, tooltip: "Answer"),
            ])
        #expect(requests == [.decline(ringing.room), .answer(ringing.room)])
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

    /// While a call is in progress a second invite is shown inside the call window as a call waiting entry with its
    /// own Answer and Decline; when the call ends its window stays open with the reason and the invite moves to
    /// a ring panel of its own.
    @Test func secondInviteDuringACallIsAWaitingEntryOfTheCallWindow() async throws {
        // Arrange
        let fixture = makeCoordinator(app: .active)
        let inCall = CallFacts.test(.connected(.good), room: "active")
        let waiting = CallFacts.test(.incoming, media: .voice, room: "waiting", session: nil)

        // Act
        fixture.coordinator.apply(inCall)
        fixture.coordinator.apply(waiting)
        let window = fixture.coordinator.window(for: inCall.room)
        let rows = window?.callViewController.waitingRows ?? []
        rows.first?.button(for: .answer)?.performClick(nil)
        let requests = await fixture.actions.next(1)
        let ringsWhileInCall = fixture.coordinator.ringRooms
        let windowsWhileInCall = fixture.coordinator.windowRooms
        fixture.coordinator.apply(CallFacts.test(.ended(.localHangup), room: "active"))

        // Assert
        #expect(windowsWhileInCall == [inCall.room])
        #expect(ringsWhileInCall.isEmpty)
        #expect(fixture.coordinator.ringRooms == [waiting.room])
        #expect(rows.count == 1)
        #expect(rows.first?.text == "\u{2068}@alice:example.org\u{2069} is calling while you are on another call")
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
