internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import WebRTC

/// What the pacer uses of WebRTC's DTMF sender (`RTCDtmfSender`): whether the audio can carry tones, the tones its
/// buffer still holds, and the call that replaces that buffer.
@MainActor
protocol ToneBuffer {
    /// Whether the audio can carry tones now.
    var canInsertDtmf: Bool { get }
    /// The tones WebRTC holds and has not started yet.
    func remainingTones() -> String
    /// Replaces WebRTC's buffer with `tones`, as `insertDTMF` does; false when WebRTC refused them.
    func insertDtmf(_ tones: String, duration: TimeInterval, interToneGap: TimeInterval) -> Bool
}

/// WebRTC's own DTMF sender as a `ToneBuffer`.
@MainActor
struct WebRTCToneBuffer: ToneBuffer {
    /// The sender.
    let sender: any RTCDtmfSender

    /// Whether WebRTC can send tones in the audio now.
    var canInsertDtmf: Bool {
        sender.canInsertDtmf
    }

    /// The tones WebRTC holds and has not started.
    func remainingTones() -> String {
        sender.remainingTones()
    }

    /// Replaces WebRTC's buffer with `tones`.
    func insertDtmf(_ tones: String, duration: TimeInterval, interToneGap: TimeInterval) -> Bool {
        sender.insertDtmf(tones, duration: duration, interToneGap: interToneGap)
    }
}

/// Hands a call's keypad tones to WebRTC one at a time, each exactly once and in the order pressed.
///
/// WebRTC's `insertDTMF` replaces its whole buffer, and its own thread takes the next tone out of that buffer when the
/// one playing ends. Reading what the buffer holds and handing it back with the new tone added is two calls into
/// WebRTC, and its thread may take a tone between them: that tone then plays, and plays again from the buffer handed
/// back (found by the calls suite: "1#5*0" pressed, "1##5*" heard). So the pacer never hands a tone to a buffer that
/// still holds one. WebRTC only ever takes tones out of its buffer, so a buffer read empty stays empty until the pacer
/// adds the next tone alone: nothing it holds is replaced and nothing is put back. Tones pressed while WebRTC still
/// holds one wait here, in order, and the pacer looks again one tone's length and gap later (10 ms later while
/// WebRTC still holds a tone). Tones that cannot be sent (the audio no longer carries tones, WebRTC refuses one, or
/// WebRTC keeps a tone for `patience`) are given up, all of them, since the ones after a lost digit would enter a
/// wrong number, and `refused` hears of it, so the call's session can tell the person (`CallMediaEvent.tonesRefused`);
/// tones given up because the call's media ended are not reported, as the call itself ends.
@MainActor
final class TonePacer {
    /// How long each tone sounds: WebRTC's and the W3C `insertDTMF` default.
    static let toneLength: TimeInterval = 0.1
    /// The silence between tones: WebRTC's and the W3C `insertDTMF` default.
    static let toneGap: TimeInterval = 0.07
    /// When the pacer looks again after handing a tone: its length and the gap after it.
    static let toneSlot = Duration.milliseconds(170)
    /// When the pacer looks again while WebRTC still holds a tone.
    static let recheck = Duration.milliseconds(10)
    /// How long WebRTC may keep a tone in its buffer before the waiting tones are given up.
    static let patience = Duration.seconds(2)

    /// The tones pressed and not yet handed to WebRTC, oldest first.
    private(set) var waiting: [DialTone] = []
    /// The tones handed to WebRTC, in order (tests and diagnostics).
    private(set) var handed: [DialTone] = []
    /// The tones given up, in order (tests and diagnostics).
    private(set) var givenUp: [DialTone] = []
    /// WebRTC's sender now, if the call's audio has one.
    var buffer: () -> (any ToneBuffer)? = { nil }
    /// Hears of the tones given up because the audio carried none, WebRTC refused one or WebRTC kept one too long.
    var refused: ([DialTone]) -> Void = { _ in }
    /// The clock the pacer looks again on, and the activity its loop is counted in.
    private let time: TimeSource
    /// Which session the tones belong to, for the log.
    private let session: MediaSessionID
    /// The loop that hands the waiting tones over, while one runs.
    private var loop: Task<Void, Never>?

    /// A pacer for `session`'s tones on `time`.
    init(session: MediaSessionID, time: TimeSource) {
        self.session = session
        self.time = time
    }

    /// Queues `tone` after every tone pressed before it and hands it over as soon as WebRTC holds none.
    func send(_ tone: DialTone) {
        waiting.append(tone)
        guard loop == nil else {
            return
        }
        let clock = OpenedClock.continuous(of: time)
        loop = time.activity.root("callMedia.tones") { [weak self] in
            await self?.run(on: clock)
        }
    }

    /// Ends the session's tones: the loop stops, and the waiting tones are given up.
    func stop() {
        loop?.cancel()
        loop = nil
        giveUp("the call's media ended", reporting: false)
    }

    /// What one look at WebRTC's buffer did.
    enum Feed: Equatable {
        /// The oldest waiting tone went to WebRTC.
        case handed
        /// WebRTC still holds a tone: nothing was handed.
        case busy
        /// The audio carries no tones now, or WebRTC refused the tone.
        case refused
    }

    /// Hands the oldest waiting tone to WebRTC when its buffer is empty, alone.
    func feed() -> Feed {
        guard let tone = waiting.first else {
            return .handed
        }
        guard let buffer = buffer(), buffer.canInsertDtmf else {
            return .refused
        }
        guard buffer.remainingTones().isEmpty else {
            return .busy
        }
        guard buffer.insertDtmf(String(tone.character), duration: Self.toneLength, interToneGap: Self.toneGap) else {
            return .refused
        }
        waiting.removeFirst()
        handed.append(tone)
        return .handed
    }

    /// Hands the waiting tones over one by one, until none waits or they are given up.
    private func run(on clock: OpenedClock) async {
        var busySince: ClockReading?
        while !waiting.isEmpty {
            let due: ClockReading
            switch feed() {
            case .handed:
                busySince = nil
                due = clock.now.advanced(by: Self.toneSlot)
            case .busy:
                let since = busySince ?? clock.now
                busySince = since
                guard clock.now < since.advanced(by: Self.patience) else {
                    giveUp("WebRTC kept a tone", reporting: true)
                    continue
                }
                due = clock.now.advanced(by: Self.recheck)
            case .refused:
                giveUp("the call's audio carries no tones or WebRTC refused one", reporting: true)
                continue
            }
            guard !waiting.isEmpty else {
                break
            }
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
        }
        loop = nil
    }

    /// Gives every waiting tone up, and tells `refused` when `reporting`.
    private func giveUp(_ reason: String, reporting: Bool) {
        guard !waiting.isEmpty else {
            return
        }
        Log.voip.notice(
            "\(self.waiting.count, privacy: .public) keypad tones were not sent, \(reason, privacy: .public): \(self.session, privacy: .public)")
        let lost = waiting
        givenUp += lost
        waiting = []
        if reporting {
            refused(lost)
        }
    }
}
