package import FabricCallMedia
package import FabricUI

/// Whether the app plays and captures through the Mac's devices or through silent stand-ins (ES 1.6.6, E5).
///
/// The shipping app uses the Mac's speakers, microphone, cameras and screens. A bundle that `scripts/bundle.sh`
/// assembled for a test suite is run by a test, and a test never makes a sound, reads a microphone or asks for a
/// permission, on a server without speakers as on the Mac: its calls play and record through the silent audio device
/// (whose microphone is a tone the suite's peer hears), its alert sounds are recorded, never played, and its capture
/// parts are those of a Mac without cameras, which asks nothing.
///
/// ```swift
/// let parts = InterfaceParts.production(recording: recording, frames: frames, time: time, devices: options.devices, paths: paths)
/// ```
nonisolated package enum AppDevices: Sendable, Equatable {
    /// The Mac's own devices: the shipping app.
    case system
    /// Silent stand-ins: a suite bundle.
    case silent
    /// Silent stand-ins whose camera and screen send drawn frames: a suite bundle launched with
    /// `FABRIC_SUITE_FEED=stand-in`, so a look sees a call's video and a shared screen without a device or a prompt.
    case standInFeed

    /// The variable that chooses the stand-in feed in a suite bundle.
    package static let feedVariable = "FABRIC_SUITE_FEED"

    /// The configuration of the call media engine.
    package var callMedia: CallMediaConfiguration {
        switch self {
        case .system: .app
        case .silent: .suiteBundle
        case .standInFeed: .standInFeed
        }
    }

    /// How call windows and ring panels go on screen: in front of every application in the shipping app, where a call
    /// that starts or rings comes to the front; among the app's own windows in a suite bundle, as its main window, so a
    /// test's call never lands over what the person at the Mac is working in.
    package var callSurfaces: SurfaceDisplay {
        switch self {
        case .system: .onScreen
        case .silent, .standInFeed: .amongOwnWindows
        }
    }

    /// Where the window's alert sounds go.
    @MainActor
    package func alertSounds() -> any AlertSounding {
        switch self {
        case .system: SystemAlertSounds()
        case .silent, .standInFeed: SilentAlertSounds()
        }
    }

    /// The cameras, capture permissions and verification camera the windows read.
    @MainActor
    package func capture() -> CaptureParts {
        switch self {
        case .system: .system()
        case .silent: .silent()
        case .standInFeed: .standIn()
        }
    }
}
