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
