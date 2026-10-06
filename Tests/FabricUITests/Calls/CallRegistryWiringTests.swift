import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// The call window against the real session registry (ES 1.6.4, 1.6.7): a press reaches the registry through
/// `RegistryCallActions`, and what the registry does comes back as the next content of the window.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CallRegistryWiringTests {
    /// A started call shows in the window as "Starting the call"; pressing Hang up ends the session with
    /// `localHangup`, the engine releases the call's media, the registry holds nothing, and the window then reads
    /// "Call ended" with every control that needs a call disabled.
    @Test func hangUpButtonEndsTheRegistrySessionAndReleasesItsMedia() async throws {
        // Arrange
        let engine = ScriptedEngine()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: engine, sender: SilentSender(), iceServers: NoIceServers(), time: .system)
        let room = CallIDs.room("wiring")
        let dependencies = CallSurfaceDependencies(
            actions: RegistryCallActions(registry: registry, devices: CallDeviceChoice()), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(),
            labels: UserIdLabels(), activity: ManualActivity(.active), display: .held)
        let coordinator = CallSurfaceCoordinator(dependencies)
        let updates = await registry.updates()
        _ = try await registry.startCall(
            in: room, target: .user(CallIDs.user("bob")), media: .voice, capture: CapturePlan(audio: .receiveOnly, video: .none))
        for snapshot in await registry.sessions() {
            coordinator.apply(snapshot)
        }
        let window = coordinator.window(for: room)
        let before = window?.callViewController.statusText
        let liveBefore = engine.live.count

        // Act
        window?.callViewController.button(for: .hangUp)?.performClick(nil)
        var ending: CallSessionSnapshot?
        for await snapshot in updates {
            if case .ended = snapshot.phase {
                ending = snapshot
                break
            }
        }
        if let ending {
            coordinator.apply(ending)
        }
        var activity = await registry.activity()
        while activity != .quiescent {
            await Task.yield()
            activity = await registry.activity()
        }

        // Assert
        #expect(before == "Starting the call")
        #expect(liveBefore == 1)
        guard case .ended(let reason)? = ending?.phase else {
            Issue.record("the session did not end: \(String(describing: ending))")
            return
        }
        #expect(reason == .localHangup)
        #expect(engine.live.isEmpty)
        #expect(engine.ended.count == 1)
        #expect(activity == .quiescent)
        #expect(coordinator.window(for: room)?.callViewController.statusText == "Call ended")
        #expect(coordinator.window(for: room)?.callViewController.button(for: .hangUp)?.isEnabled == false)
    }
}
