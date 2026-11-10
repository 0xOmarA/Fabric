package import FabricCallMedia

/// Whether the app plays and captures through the Mac's devices or through silent stand-ins (ES 1.6.6, E5).
///
/// The shipping app uses the Mac's speakers, microphone, cameras and screens. A bundle that `scripts/bundle.sh`
/// assembled for a test suite is run by a test, and a test never makes a sound, reads a microphone or asks for a
/// permission, on a server without speakers as on the Mac: its calls play and record through the silent audio device
/// (whose microphone is a tone the suite's peer hears) and its alert sounds are recorded, never played.
///
/// ```swift
/// let parts = InterfaceParts.production(recording: recording, frames: frames, time: time, devices: options.devices)
/// ```
nonisolated package enum AppDevices: Sendable, Equatable {
    /// The Mac's own devices: the shipping app.
    case system
    /// Silent stand-ins: a suite bundle.
    case silent

    /// The configuration of the call media engine.
    package var callMedia: CallMediaConfiguration {
        switch self {
        case .system: .app
        case .silent: .suiteBundle
        }
    }

    /// Where the window's alert sounds go.
    @MainActor
    package func alertSounds() -> any AlertSounding {
        switch self {
        case .system: SystemAlertSounds()
        case .silent: SilentAlertSounds()
        }
    }
}
