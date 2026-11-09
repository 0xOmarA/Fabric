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
    /// The production options' devices.
    static func shipping() -> AppDevices { AppLaunchOptions.production.devices }
    /// A media viewer on screen.
    static func viewer(_ files: MediaFiles) -> MediaViewing { MediaViewing(opener: MediaOpener(files: files), presentation: .onScreen) }
    /// Quick Look on screen.
    static func preview() -> QuickLookPresenter { QuickLookPresenter(presentation: SurfacePresentation.onScreen) }
    /// Players off screen, which never play.
    static func hidden() -> AVMediaViewers { AVMediaViewers(presentation: .offscreen(SurfaceRecorder())) }
    /// The app's alert sounds over an output of their own.
    static func recorded() -> any AlertSounding { SystemAlertSounds { _ in } }
}
