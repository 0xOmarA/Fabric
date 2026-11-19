import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// Turn On Camera says how it ended (DESIGN.md 3.25.5, 3.25.9): a camera that did not start, a change the other side did
/// not answer or a call that no longer offered it reads "Couldn't turn on the camera" in the window's title for its 3 s,
/// a refusal by the system's camera privacy setting reads "Fabric isn't allowed to use the camera", and a camera that
/// turned on, or a call that ended first, adds no text.
@MainActor
@Suite
struct CallCameraOutcomeTests {
    /// Each outcome of the press and the title the window shows after it.
    @Test(arguments: [
        CameraPress(answer: .failed(.capture(.deviceUnavailable(.camera))), title: "Couldn't turn on the camera"),
        CameraPress(answer: .failed(.negotiationFailed), title: "Couldn't turn on the camera"),
        CameraPress(answer: .unavailable, title: "Couldn't turn on the camera"),
        CameraPress(answer: .failed(.capture(.permissionDenied(.camera))), title: "Fabric isn't allowed to use the camera"),
        CameraPress(answer: .changed, title: nil),
        CameraPress(answer: .failed(.callEnded), title: nil),
    ])
    func turnOnCameraSaysHowItEnded(_ press: CameraPress) async throws {
        // Arrange
        let actions = RecordingActions()
        actions.cameraAnswer = press.answer
        let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)
        let controller = CallViewController(
            content: CallWindowContent(CallFacts.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: offered))),
            actions: actions, surfaces: QuietSurfaces(), deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()),
            menus: RecordingMenus(), labels: UserIdLabels())
        controller.loadViewIfNeeded()
        let name = controller.nameCapsuleText

        // Act
        controller.button(for: .camera)?.performClick(nil)
        let requested = await actions.next(1)
        await controller.pressesSettled()
        let title = controller.nameCapsuleText

        // Assert
        #expect(requested.map { if case .turnOnCamera = $0 { true } else { false } } == [true], "\(requested)")
        #expect(title == (press.title ?? name))
    }
}

/// One outcome of Turn On Camera and the title it leaves; nil leaves the peer's name.
struct CameraPress: Sendable, CustomTestStringConvertible {
    /// How the change ended.
    let answer: MediaChangeOutcome
    /// The title shown after it, when it shows a failure.
    let title: String?

    /// The outcome, for the test's name.
    var testDescription: String { "\(answer)" }
}
