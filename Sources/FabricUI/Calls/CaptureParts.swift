package import FabricCallMedia

/// The Mac's capture devices as Fabric's windows read them (ES 1.6.6, 1.8.11, E5): the cameras Settings and the call
/// window's device menu list, the camera and microphone permissions Settings shows, and the camera the verification
/// sheet scans with.
///
/// The shipping app's are the Mac's (`system()`): its cameras, AVFoundation's statuses with the prompt behind
/// `SystemDeviceGate`, and the gated camera of `SystemQRCodeCameras`. A suite bundle's are `silent()`, a Mac without
/// cameras; every test passes stand-ins of its own, so no test lists the Mac's cameras, reads its permissions, opens a
/// camera or raises a prompt, and what a test sees never depends on the Mac it runs on.
///
/// ```swift
/// let capture = devices == .system ? CaptureParts.system() : CaptureParts.silent()
/// ```
@MainActor
package struct CaptureParts {
    /// The cameras connected now.
    package let cameras: any CameraListing
    /// The camera's and the microphone's presence, authorisation and prompt.
    package let access: any CaptureAccessProvider
    /// The verification sheet's camera.
    package let qrCameras: any QRCodeCameras

    /// Parts from their values.
    package init(cameras: any CameraListing, access: any CaptureAccessProvider, qrCameras: any QRCodeCameras) {
        self.cameras = cameras
        self.access = access
        self.qrCameras = qrCameras
    }

    /// The Mac's devices: the shipping app's parts.
    package static func system() -> CaptureParts {
        let access = SystemCaptureAccess()
        return CaptureParts(cameras: SystemCameras(), access: access, qrCameras: SystemQRCodeCameras(access: access))
    }

    /// A Mac without cameras or microphones, which asks nothing: a suite bundle's parts.
    package static func silent() -> CaptureParts {
        CaptureParts(cameras: NoCameras(), access: NoCaptureAccess(), qrCameras: AbsentQRCodeCameras())
    }

    /// The stand-in feed's parts (`FABRIC_SUITE_FEED=stand-in`): one stand-in camera, present and allowed, whose video
    /// the engine draws; still no device opened and nothing asked.
    package static func standIn() -> CaptureParts {
        CaptureParts(cameras: StandInCameras(), access: StandInCaptureAccess(), qrCameras: AbsentQRCodeCameras())
    }
}

/// The stand-in feed's one camera, whose frames the engine draws.
package struct StandInCameras: CameraListing {
    /// The stand-in camera's identifier.
    package static let uniqueID = "fabric.stand-in.camera"

    /// One camera.
    package init() {}

    /// The stand-in camera.
    package func cameras() -> [CameraDescription] {
        [CameraDescription(uniqueID: Self.uniqueID, name: "Stand-in Camera")]
    }
}

/// A Mac without cameras.
package struct NoCameras: CameraListing {
    /// No camera.
    package init() {}

    /// None.
    package func cameras() -> [CameraDescription] {
        []
    }
}
