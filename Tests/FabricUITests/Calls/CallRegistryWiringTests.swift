import AppKit
import FabricCore
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// The call window against the real session registry (ES 1.6.4, 1.6.7): a press reaches the registry through
/// `RegistryCallActions`, and what the registry does comes back as the next content of the window.
@MainActor
@Suite
struct CallRegistryWiringTests {
    /// A started call shows in the window as "Calling…"; pressing End ends the session with `localHangup`, the
    /// engine releases the call's media, the registry holds nothing, and the window then reads "Call ended" with its
    /// control row gone and Close in its place. The press's request is awaited until the registry
    /// returns from it, so the registry is read once, after the hang-up carried out its last effect, and the session's
    /// updates are read only once the registry reports the call finished, so a hang-up that ends nothing fails at once.
    @Test func hangUpButtonEndsTheRegistrySessionAndReleasesItsMedia() async throws {
        // Arrange
        let engine = ScriptedEngine()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: engine, sender: SilentSender(), iceServers: NoIceServers(),
            time: ManualTimeSource().timeSource)
        let room = CallIDs.room("wiring")
        let actions = CompletingActions(RegistryCallActions(registry: registry, devices: CallDeviceChoice()))
        let dependencies = CallSurfaceDependencies(
            actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(),
            labels: UserIdLabels(), activity: ManualActivity(.active), display: .held)
        let coordinator = CallSurfaceCoordinator(dependencies)
        let updates = await registry.updates()
        let call = try await registry.startCall(
            in: room, target: .user(CallIDs.user("bob")), media: .voice, capture: CapturePlan(audio: .receiveOnly, video: .none))
        for snapshot in await registry.sessions() {
            coordinator.apply(snapshot)
        }
        let window = coordinator.window(for: room)
        let before = window?.callViewController.statusText
        let liveBefore = engine.live.count

        // Act
        window?.callViewController.button(for: .hangUp)?.performClick(nil)
        let completed = await actions.completed(1)
        let outcome = await registry.outcome(of: call)
        var ending: CallSessionSnapshot?
        if outcome != nil {
            for await snapshot in updates {
                if case .ended = snapshot.phase {
                    ending = snapshot
                    break
                }
            }
        }
        if let ending {
            coordinator.apply(ending)
        }
        let activity = await registry.activity()

        // Assert
        #expect(before == "Calling\u{2026}")
        #expect(liveBefore == 1)
        guard case .ended(let reason)? = ending?.phase else {
            Issue.record("the session did not end: \(String(describing: ending))")
            return
        }
        #expect(reason == .localHangup)
        #expect(outcome == .localHangup)
        #expect(completed == [.hangUp(room)])
        #expect(engine.live.isEmpty)
        #expect(engine.ended.count == 1)
        #expect(activity == .quiescent)
        #expect(coordinator.window(for: room)?.callViewController.statusText == "Call ended")
        #expect(coordinator.window(for: room)?.callViewController.drawnRow.isEmpty == true)
        #expect(coordinator.window(for: room)?.callViewController.button(for: .close)?.isHidden == false)
    }
}
