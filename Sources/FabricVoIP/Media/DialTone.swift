/// One key of a telephone keypad, sent as DTMF in the call's audio (v1.19 `voip_events.md` "DTMF": "Matrix clients can
/// send DTMF as specified by WebRTC").
///
/// WebRTC sends a tone as an RFC 4733 telephone event in the RTP stream of the call's audio sender, which needs the
/// peer to have negotiated a `telephone-event` codec; no Matrix event carries it. The twelve keys of a phone keypad are
/// the tones a person can send; RFC 4733's A to D are left out because no keypad Fabric shows has them.
package enum DialTone: Sendable, Hashable, CaseIterable {
    /// The key 1.
    case one
    /// The key 2.
    case two
    /// The key 3.
    case three
    /// The key 4.
    case four
    /// The key 5.
    case five
    /// The key 6.
    case six
    /// The key 7.
    case seven
    /// The key 8.
    case eight
    /// The key 9.
    case nine
    /// The key *.
    case star
    /// The key 0.
    case zero
    /// The key #.
    case pound

    /// The keys in keypad order: three to a row, `*`, `0` and `#` on the last.
    package static let keypad: [DialTone] = allCases

    /// The tone's character in WebRTC's `insertDTMF` tone string and on its key.
    package var character: Character {
        switch self {
        case .one: "1"
        case .two: "2"
        case .three: "3"
        case .four: "4"
        case .five: "5"
        case .six: "6"
        case .seven: "7"
        case .eight: "8"
        case .nine: "9"
        case .star: "*"
        case .zero: "0"
        case .pound: "#"
        }
    }

    /// The tone of a typed character, `nil` for any character that is not on the keypad.
    package init?(character: Character) {
        guard let tone = Self.allCases.first(where: { $0.character == character }) else {
            return nil
        }
        self = tone
    }
}

/// Whether a call's audio can carry DTMF now, as WebRTC's `RTCDtmfSender.canInsertDtmf` reads it: the audio sender has a
/// track, sends, and the peer negotiated a `telephone-event` codec. A peer that offers no such codec (aiortc as
/// shipped), a receive-only call and a held call all read `unavailable`, so the keypad is never offered for tones that
/// cannot be sent.
package enum KeypadAvailability: Sendable, Hashable {
    /// Tones can be sent.
    case available
    /// Tones cannot be sent.
    case unavailable
}

/// Whether a keypad tone pressed went to the call.
package enum ToneOutcome: Sendable, Equatable {
    /// The call took the tone: it is sent after the tones pressed before it.
    case taken
    /// The call could not take it (not connected, on hold, reconnecting, or its audio carries no tones): nothing was
    /// sent.
    case notSent
}
