internal import FabricCallMedia
internal import FabricCore
internal import FabricPlatform
internal import FabricUI
internal import FabricVoIP
internal import Foundation
internal import os

/// The suite self-tests the app role runs instead of the UI (backbone 1.4.1 "Test-suite arguments"), only in a bundle
/// assembled for a test suite.
///
/// `webrtc` is ES-S2 of ES 4.3: it creates the `RTCPeerConnectionFactory` and a peer connection with receive-only
/// audio, makes an offer and ends the session, which proves that `Contents/Frameworks/WebRTC.framework` is found
/// through the executable's rpath and loads under the bundle's signature. Self-tests run only in a suite bundle, so its
/// engine is the suite bundle's (`CallMediaConfiguration.suiteBundle`): it opens no audio device and no capture device,
/// so it makes no sound and shows no permission prompt. `media` (CR-W12-88) decodes the bundled ring
/// sound through AVFoundation and plays it through an `AVAudioEngine` in offline manual rendering mode
/// (`MediaPlaybackCheck.play`), which proves that the decoders and the audio render path load under the hardened
/// runtime without opening the Mac's output device: it passes only when the render carried the ring's sound, never a
/// render of silence; a render that never ends runs into `bound`. AA-P5's
/// main-executable leg and `bundledAppIsHardenedAndCallsStillWork` run both.
///
/// `deliveredNotifications` and `removeNotifications` read and empty what Notification Center holds for the bundle
/// (`DeliveredContents`), reported as one `delivered` line: the acceptance runner reads the notifications the real app
/// posted, with their text, and removes them all when a check ends. They run before `app.lock`, so they work beside a
/// running app and agent of the same bundle, whose notifications they are. `notificationPermission` reports the bundle's
/// notification permission as macOS gives it and `requestNotificationPermission` asks for it first, the one self-test that
/// can show the system's prompt (`NotificationPermissionCheck`); both need a data root of the run's own.
///
/// The call engine is main-actor isolated, so `AppRole` waits for a self-test on a thread of its own, bounded by
/// `bound`, while the main thread serves the main queue; blocking the main thread for it, as the role once did,
/// deadlocked every run.
///
/// ```swift
/// let status = await SelfTest.media.run(recording: recording, time: time)
/// ```
enum SelfTest: Sendable {
    /// ES-S2.
    case webrtc
    /// Media playback.
    case media
    /// Report Notification Center's notifications of the bundle.
    case deliveredNotifications
    /// Remove them, and report what is left.
    case removeNotifications
    /// Report the notification permission.
    case notificationPermission
    /// Ask for the notification permission, then report it.
    case requestNotificationPermission

    /// How long a self-test may take before the process exits with `EXIT_FAILURE`: thirty minutes for the permission
    /// request, which waits for the owner to answer the system's prompt (a request whose process ended before the
    /// answer once left an identity decided as denied, Tests/Platform/ManualChecks.md), thirty seconds for every other.
    /// Nonisolated, because `AppRole` reads it on the thread that waits for the self-test, off the main actor.
    nonisolated var bound: Duration {
        switch self {
        case .requestNotificationPermission: .seconds(1800)
        case .webrtc, .media, .deliveredNotifications, .removeNotifications, .notificationPermission: .seconds(30)
        }
    }

    /// The self-test `choice` names, if any.
    nonisolated init?(_ choice: SelfTestChoice) {
        switch choice {
        case .none: return nil
        case .webrtc: self = .webrtc
        case .media: self = .media
        case .deliveredNotifications: self = .deliveredNotifications
        case .removeNotifications: self = .removeNotifications
        case .notificationPermission: self = .notificationPermission
        case .requestNotificationPermission: self = .requestNotificationPermission
        }
    }

    /// Runs the self-test on the role's clocks `time`; returns the process's exit status.
    func run(recording: any LaunchRecording, time: TimeSource) async -> Int32 {
        switch self {
        case .webrtc: await Self.webrtc(recording: recording, time: time)
        case .media: await Self.media(recording: recording, sound: Bundle.main.url(forResource: "fabric-ring", withExtension: "caf", subdirectory: "Sounds"))
        case .deliveredNotifications: await Self.notifications(.read, recording: recording, contents: DeliveredContents())
        case .removeNotifications: await Self.notifications(.removeAll, recording: recording, contents: DeliveredContents())
        case .notificationPermission: await Self.permission(asking: false, recording: recording, check: NotificationPermissionCheck())
        case .requestNotificationPermission: await Self.permission(asking: true, recording: recording, check: NotificationPermissionCheck())
        }
    }

    /// Asks for the notification permission when `asking`, then records it as one `notificationPermission` line, and
    /// passes; returns the exit status.
    static func permission(asking: Bool, recording: any LaunchRecording, check: any NotificationPermissionChecking) async -> Int32 {
        if asking {
            _ = await check.request()
        }
        recording.record(.notificationPermission(await check.read()))
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Reads or empties `contents`, records what it then holds as one `delivered` line, and passes; returns the exit
    /// status.
    static func notifications(_ step: NotificationContentsStep, recording: any LaunchRecording, contents: DeliveredContents) async -> Int32 {
        let entries: [DeliveredContentEntry] =
            switch step {
            case .read: await contents.read()
            case .removeAll: await contents.removeAll()
            }
        recording.record(.delivered(entries))
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Runs the WebRTC self-test on the role's clocks `time`; returns the process's exit status.
    static func webrtc(recording: any LaunchRecording, time: TimeSource) async -> Int32 {
        let engine = WebRTCCallEngine(configuration: .suiteBundle, time: time)
        do {
            let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .none)))
            _ = try await engine.makeOffer(session, .none)
            await engine.end(session)
        } catch {
            return failed("the WebRTC self-test failed", String(describing: error), recording: recording)
        }
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Runs the media self-test on `sound`, the bundle's ring sound, decoding it and then playing it with `player`;
    /// returns the process's exit status. `player` is `MediaPlaybackCheck.play`, the offline render, in the bundle; a test
    /// passes its own, which records what would have played, so a sound that decodes but that the player refuses can be
    /// shown to fail the self-test without a bundle.
    static func media(
        recording: any LaunchRecording, sound: URL?, player: @Sendable (URL) async -> MediaPlaybackStart = MediaPlaybackCheck.play
    ) async -> Int32 {
        guard let sound else {
            return failed("the media self-test failed", "the bundle has no Sounds/fabric-ring.caf", recording: recording)
        }
        if case .failed(let failure) = await MediaPlaybackCheck.decode(sound) {
            return failed("the media self-test could not decode the ring sound", String(describing: failure), recording: recording)
        }
        if case .refused(let reason) = await player(sound) {
            return failed("the media self-test could not start the ring sound", reason, recording: recording)
        }
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Logs and records a failure; returns `EXIT_FAILURE`.
    private static func failed(_ message: String, _ reason: String, recording: any LaunchRecording) -> Int32 {
        Log.voip.error("\(message, privacy: .public): \(reason, privacy: .public)")
        recording.record(.selfTest(.failed(reason)))
        return EXIT_FAILURE
    }
}

/// What a notification self-test does to the bundle's notifications before it reports them.
enum NotificationContentsStep: Sendable {
    /// Nothing: it reports them.
    case read
    /// Removes every delivered and pending one, then reports what is left.
    case removeAll
}
