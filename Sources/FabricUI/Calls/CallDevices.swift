package import FabricVoIP
internal import AVKit

/// The camera the user chose for calls, read when a call starts or is answered.
///
/// The engine fixes a call's camera when the call's media is prepared (`VideoCapture.camera(CameraChoice)`),
/// and it has no operation that swaps it while the call runs, so the device menu records the choice for the
/// next call; a pinned camera that disappears falls back to the system default inside the engine (ES 1.6.6).
/// Audio input and output follow the macOS defaults, so the menu offers no choice for them.
package final class CallDeviceChoice {
    /// The camera the next call uses.
    package private(set) var camera: CameraChoice

    /// A choice that starts at `camera`.
    package init(camera: CameraChoice = .systemDefault) {
        self.camera = camera
    }

    /// Uses `camera` for the next call.
    package func select(_ camera: CameraChoice) {
        self.camera = camera
    }
}

/// A camera as the device menu lists it.
nonisolated package struct CameraDescription: Sendable, Equatable {
    /// `AVCaptureDevice.uniqueID`, which pins the camera.
    package let uniqueID: String
    /// The name the system gives the camera.
    package let name: String

    /// A camera with this identifier and name.
    package init(uniqueID: String, name: String) {
        self.uniqueID = uniqueID
        self.name = name
    }
}

/// Where the device menu learns which cameras are connected.
package protocol CameraListing {
    /// The cameras connected now, in the order the system lists them.
    func cameras() -> [CameraDescription]
}

/// The system's cameras.
package struct SystemCameras: CameraListing {
    /// A listing of the machine's cameras.
    package init() {}

    /// The built-in, external and Continuity cameras the system reports.
    package func cameras() -> [CameraDescription] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified)
        return discovery.devices.map { CameraDescription(uniqueID: $0.uniqueID, name: $0.localizedName) }
    }
}
