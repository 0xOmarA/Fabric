import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// Turn On Camera reports the result without obscuring the identity or leaving audio continuity to inference.
@MainActor
@Suite
struct CallCameraOutcomeTests {
    /// Each outcome of the press and the title the window shows after it.
    @Test(arguments: [
        CameraPress(answer: .failed(.capture(.deviceUnavailable(.camera))), title: "Couldn't turn on the camera. Audio continues."),
        CameraPress(answer: .failed(.negotiationFailed), title: "Couldn't turn on the camera. Audio continues."),
        CameraPress(answer: .unavailable, title: "Couldn't turn on the camera. Audio continues."),
        CameraPress(answer: .failed(.capture(.permissionDenied(.camera))), title: "Camera access denied. Audio continues."),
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
        let normal = controller.statusText

        // Act
        controller.button(for: .camera)?.performClick(nil)
        let requested = await actions.next(1)
        await controller.pressesSettled()
        let status = controller.statusText

        // Assert
        #expect(requested.map { if case .turnOnCamera = $0 { true } else { false } } == [true], "\(requested)")
        #expect(status == (press.title ?? normal))
        #expect(controller.nameCapsuleText.hasPrefix("Call with"))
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
