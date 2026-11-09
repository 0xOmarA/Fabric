import AppKit
import AVFoundation
import FabricAppRole

/// Plays to the Mac's output.
@MainActor
enum Sounds {
    /// A beep.
    static func beep() { NSSound.beep() }
    /// A player.
    static func player(_ url: URL) -> AVPlayer { AVPlayer(url: url) }
    /// An audio engine bound to the output device.
    static func engine() -> AVAudioEngine { AVAudioEngine() }
    /// A system sound.
    static func alert() { AudioServicesPlayAlertSound(kSystemSoundID_UserPreferredAlert) }
    /// The app's alert sounds.
    static func alerts() -> any AlertSounding { SystemAlertSounds() }
    /// The app's devices.
    static func parts() -> AppDevices { AppDevices.system }
    /// The app's devices as an argument.
    static func production(_ time: TimeSource) -> InterfaceParts {
        InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .system)
    }
}
