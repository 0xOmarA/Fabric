internal import FabricCore
internal import FabricWebRTCAudio
internal import Foundation
internal import Synchronization

/// The audio device of a factory that must open none of the Mac's (`CallAudioDevices.silent`; ES 1.6.6, E5): the engine
/// of every automated test, of the test host and of a bundle assembled for a test suite.
///
/// WebRTC's audio device module (`ObjCAudioDeviceModule`, which the factory builds over it) calls it on WebRTC's own
/// thread to initialise, start and stop playout and recording, and it opens nothing. The engine's `SilentAudioPump`
/// stands in for the hardware instead: every 10 ms of the engine's clock while a call is connected it calls `tick()`,
/// which, while playout runs, pulls 10 ms of the mixed received audio from WebRTC exactly as a speaker's render callback
/// would (that pull is what makes WebRTC decode the audio and measure its level, the inbound `audioLevel` the call tests
/// read) and drops the samples after measuring their level and pitch; and, while recording runs,
/// delivers 10 ms of a 440 Hz tone, the synthetic microphone a sending audio track carries. Nothing reaches a speaker and nothing is read
/// from a microphone, so a call makes no sound and needs no device or permission, on a server without either as on the
/// Mac. The pointer work of both directions is in `SilentAudioIsland`.
///
/// ```swift
/// let device = SilentAudioDevice()
/// let factory = RTCPeerConnectionFactory(encoderFactory: encoders, decoderFactory: decoders, audioDevice: device)
/// device.tick()
/// ```
final class SilentAudioDevice: NSObject, RTCAudioDevice, Sendable {
    /// The sample rate of both directions, WebRTC's native rate.
    static let sampleRate = Int(FabricCallAudioFormat().mSampleRate)
    /// The time one `tick()` stands for.
    static let tickInterval = Duration.milliseconds(10)
    /// Mono samples per tick: 10 ms at `sampleRate`.
    static let framesPerTick = sampleRate / 100
    /// The frequency of the recorded tone, in hertz.
    static let toneFrequency = 440.0
    /// The peak of the recorded tone, about a quarter of full scale.
    static let toneAmplitude = 8_000.0

    /// WebRTC's delegate, the directions' states and what the device has done.
    private let state = Mutex(SilentAudioState())

    /// What the device has played to nothing and recorded so far.
    var reading: SilentAudioReading {
        state.withLock { $0.reading }
    }

    /// The input sample rate.
    var deviceInputSampleRate: Double { Double(Self.sampleRate) }
    /// One tick of input.
    var inputIOBufferDuration: TimeInterval { 0.01 }
    /// Mono input.
    var inputNumberOfChannels: Int { 1 }
    /// No input latency.
    var inputLatency: TimeInterval { 0 }
    /// The output sample rate.
    var deviceOutputSampleRate: Double { Double(Self.sampleRate) }
    /// One tick of output.
    var outputIOBufferDuration: TimeInterval { 0.01 }
    /// Mono output.
    var outputNumberOfChannels: Int { 1 }
    /// No output latency.
    var outputLatency: TimeInterval { 0 }

    /// Whether WebRTC handed over its delegate and has not terminated the device since.
    var isInitialized: Bool {
        state.withLock { $0.delegate != nil }
    }

    /// Keeps WebRTC's delegate, through which the ticks pull and deliver audio.
    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        state.withLock { $0.delegate = delegate }
        return true
    }

    /// Forgets the delegate and stops both directions; what was played and recorded stays readable.
    func terminateDevice() -> Bool {
        state.withLock { state in
            state.delegate = nil
            state.playout = .off
            state.playoutCheck = SilentPlayoutCheck()
            state.recording = .off
        }
        return true
    }

    /// Whether playout was initialised or runs.
    var isPlayoutInitialized: Bool {
        state.withLock { $0.playout != .off }
    }

    /// Prepares playout; nothing is opened.
    func initializePlayout() -> Bool {
        state.withLock { state in
            if state.playout == .off {
                state.playout = .initialized
            }
        }
        return true
    }

    /// Whether playout runs.
    var isPlaying: Bool {
        state.withLock { $0.playout == .running }
    }

    /// Starts playout: the ticks pull the received audio from now on.
    func startPlayout() -> Bool {
        state.withLock { $0.playout = .running }
        return true
    }

    /// Stops playout, and logs what playout pulled so far: the record a real-app check of a bundle assembled for a test
    /// suite reads to know the received audio was decoded and was not silence (row G1), since nothing reaches a speaker.
    func stopPlayout() -> Bool {
        let reading = state.withLock { state -> SilentPlayoutCheck in
            state.playout = .off
            let check = state.playoutCheck
            state.playoutCheck = SilentPlayoutCheck()
            return check
        }
        Log.voip.notice(
            "silent audio device stopped playout: \(reading.frames, privacy: .public) voiced frames, loudest \(reading.peak, privacy: .public), \(reading.pitch, privacy: .public) Hz")
        return true
    }

    /// Whether recording was initialised or runs.
    var isRecordingInitialized: Bool {
        state.withLock { $0.recording != .off }
    }

    /// Prepares recording; no microphone is opened.
    func initializeRecording() -> Bool {
        state.withLock { state in
            if state.recording == .off {
                state.recording = .initialized
            }
        }
        return true
    }

    /// Whether recording runs.
    var isRecording: Bool {
        state.withLock { $0.recording == .running }
    }

    /// Starts recording: the ticks deliver the tone from now on.
    func startRecording() -> Bool {
        state.withLock { $0.recording = .running }
        return true
    }

    /// Stops recording.
    func stopRecording() -> Bool {
        state.withLock { $0.recording = .off }
        return true
    }

    /// Stands in for 10 ms of the hardware: while playout runs, pulls 10 ms of the received audio from WebRTC and drops
    /// it; while recording runs, delivers the next 10 ms of the tone. Called from one thread only (the engine's main
    /// actor), as WebRTC expects of a device's render and capture callbacks.
    func tick() {
        let due = state.withLock { state -> SilentTick? in
            guard let delegate = state.delegate else {
                return nil
            }
            let tick = SilentTick(
                delegate: delegate, playing: state.playout == .running, recording: state.recording == .running,
                sampleTime: state.sampleTime, recordedFrames: state.reading.recordedFrames)
            state.sampleTime += Int64(Self.framesPerTick)
            return tick
        }
        guard let due else {
            return
        }
        if due.playing {
            let samples = SilentAudioIsland.pull(Self.framesPerTick, from: due.delegate, at: due.sampleTime)
            state.withLock { state in
                guard state.playout == .running else {
                    return
                }
                state.playoutCheck.observe(samples)
                state.reading.playedFrames += Self.framesPerTick
                state.reading.loudestPlayed = max(state.reading.loudestPlayed, state.playoutCheck.peak)
            }
        }
        if due.recording {
            SilentAudioIsland.deliver(Self.tone(from: due.recordedFrames, count: Self.framesPerTick), to: due.delegate, at: due.sampleTime)
            state.withLock { $0.reading.recordedFrames += Self.framesPerTick }
        }
    }

    /// `count` samples of the tone, starting at sample `first` of the recording, so consecutive ticks join without a
    /// click.
    static func tone(from first: Int, count: Int) -> [Int16] {
        (first..<first + count).map { index in
            let phase = 2 * Double.pi * toneFrequency * Double(index) / Double(sampleRate)
            return Int16(sin(phase) * toneAmplitude)
        }
    }
}

/// What a `SilentAudioDevice` played to nothing and recorded: the record a call test reads instead of a speaker.
package struct SilentAudioReading: Sendable, Equatable {
    /// Received samples pulled from WebRTC and dropped.
    package var playedFrames = 0
    /// The magnitude of the loudest of them, 0 to 32 768: above zero once WebRTC decoded audio that was not silence.
    package var loudestPlayed = 0
    /// Samples of the tone delivered to WebRTC as recorded audio.
    package var recordedFrames = 0

    /// Nothing played or recorded yet.
    package init() {}
}

/// The state behind a `SilentAudioDevice`'s lock.
private struct SilentAudioState {
    /// WebRTC's delegate, between `initialize(with:)` and `terminateDevice()`.
    var delegate: (any RTCAudioDeviceDelegate)?
    /// Playout.
    var playout = SilentDirection.off
    /// Recording.
    var recording = SilentDirection.off
    /// The sample time of the next tick, from the device's creation.
    var sampleTime: Int64 = 0
    /// What was played and recorded.
    var reading = SilentAudioReading()
    /// What this playout session heard, cleared when it ends.
    var playoutCheck = SilentPlayoutCheck()
}

/// Approximate pitch of the call fixture's tone, counting from one positive-going zero crossing to the next.
private struct SilentPlayoutCheck {
    private(set) var peak = 0
    private(set) var frames = 0
    private var cycles = 0
    private var previous: Int16 = 0

    var pitch: Int {
        frames == 0 ? 0 : cycles * SilentAudioDevice.sampleRate / frames
    }

    mutating func observe(_ samples: [Int16]) {
        let loudest = samples.reduce(0) { max($0, abs(Int($1))) }
        peak = max(peak, loudest)
        // Skip startup silence and the decoder's fading tail at the end of a lost packet.
        guard loudest > 500 else {
            previous = 0
            return
        }
        frames += samples.count
        for sample in samples {
            if previous <= 0 && sample > 0 {
                cycles += 1
            }
            previous = sample
        }
    }
}

/// One direction of the device.
private enum SilentDirection: Equatable {
    /// Neither initialised nor running.
    case off
    /// Initialised, not running.
    case initialized
    /// Running: the ticks move its audio.
    case running
}

/// What one tick does, read under the lock and done outside it, so WebRTC is never called with the lock held.
private struct SilentTick: Sendable {
    /// WebRTC's delegate.
    let delegate: any RTCAudioDeviceDelegate
    /// Whether to pull received audio.
    let playing: Bool
    /// Whether to deliver the tone.
    let recording: Bool
    /// The tick's sample time.
    let sampleTime: Int64
    /// Tone samples delivered before this tick.
    let recordedFrames: Int
}

/// The engine's stand-in for the audio hardware's clock: while one of the engine's sessions has its media connected (the
/// only time audio can flow), a tracked root of the engine's time source's activity (BB 6.4, 3.7) calls the silent
/// device's `tick()` at every 10 ms point of the engine's clock (`TickGrid`, so a late tick is followed by the next
/// point, not by the ones it missed), on the main actor. A test on a manual clock moves the audio exactly as far as it
/// advances the clock; the call rig advances it with the peer's real-time video, so audio flows at its real pace. An
/// engine with no connected session keeps no tick loop, so its clock holds only the sleepers of its own parts.
@MainActor
final class SilentAudioPump {
    /// The device the ticks drive.
    let device: SilentAudioDevice
    /// The clocks the ticks follow and the activity the loop is counted in.
    private let time: TimeSource
    /// The loop while running.
    private var loop: Task<Void, Never>?

    /// A stopped pump of `device` on `time`.
    init(device: SilentAudioDevice, time: TimeSource) {
        self.device = device
        self.time = time
    }

    /// Starts ticking, the first tick at once; a running pump is left alone.
    func start() {
        guard loop == nil else {
            return
        }
        let clock = OpenedClock.continuous(of: time)
        loop = time.activity.root("callMedia.silentAudio") { [self] in
            await self.run(on: clock)
        }
    }

    /// Stops ticking.
    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Ticks at each point `n × 10 ms` of `clock` after now until the loop is cancelled.
    private func run(on clock: OpenedClock) async {
        let grid = TickGrid(interval: SilentAudioDevice.tickInterval)
        var due = clock.now
        while true {
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            device.tick()
            due = grid.deadline(after: due, now: clock.now)
        }
    }
}
