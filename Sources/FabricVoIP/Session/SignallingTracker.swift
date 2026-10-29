internal import FabricCore

/// The undelivered signalling sends of one session and the deadline they impose (ES 1.6.4, attack R1-IC-12).
///
/// A send's 10 s counts from its first transmit attempt, never from submission: a send that waits for key
/// shares or the once-per-boot identity gate is not late. An invite or answer additionally has a delivery
/// bound, the end of the invite's lifetime, after which the call cannot be set up whatever the transmit state.
struct SignallingTracker: Sendable, Equatable {
    /// How long a send may stay undelivered after its first transmit attempt.
    static let transmitDeadline = Duration.seconds(10)

    /// The undelivered sends by ticket.
    private var pending: [SignalTicket: PendingSignal] = [:]

    /// Starts tracking a submitted send.
    mutating func track(_ ticket: SignalTicket, purpose: SignalPurpose, deliverBy bound: DeliveryBound) {
        pending[ticket] = PendingSignal(purpose: purpose, transmit: .notAttempted, bound: bound)
    }

    /// Records a transmit attempt; only the first one starts the deadline.
    mutating func attempted(_ ticket: SignalTicket, at now: ClockReading) {
        guard let signal = pending[ticket], case .notAttempted = signal.transmit else {
            return
        }
        pending[ticket] = PendingSignal(purpose: signal.purpose, transmit: .attempted(since: now), bound: signal.bound)
    }

    /// Stops tracking a delivered send and returns what it was, or `nil` when it was not tracked.
    mutating func delivered(_ ticket: SignalTicket) -> SignalPurpose? {
        pending.removeValue(forKey: ticket)?.purpose
    }

    /// Whether `ticket` is a tracked send.
    func tracks(_ ticket: SignalTicket) -> Bool {
        pending[ticket] != nil
    }

    /// The earliest instant at which a tracked send is late.
    var deadline: ClockReading? {
        pending.values.compactMap(\.deadline).min()
    }

    /// Whether a tracked send is late at `now`.
    func isLate(at now: ClockReading) -> Bool {
        deadline.map { $0 <= now } ?? false
    }
}

/// What a tracked send carries.
enum SignalPurpose: Sendable, Equatable {
    /// The invite.
    case invite
    /// The answer.
    case answer
    /// Candidates, select_answer, negotiation.
    case other
}

/// Whether a send must be delivered by a fixed instant regardless of its transmit state.
enum DeliveryBound: Sendable, Equatable {
    /// Only the transmit deadline applies.
    case transmitOnly
    /// The send must be delivered by this instant (the end of the invite's lifetime).
    case by(ClockReading)
}

/// One undelivered send.
private struct PendingSignal: Sendable, Equatable {
    /// What it carries.
    let purpose: SignalPurpose
    /// Whether its transmit request was issued.
    let transmit: TransmitState
    /// Its delivery bound.
    let bound: DeliveryBound

    /// The instant it becomes late: 10 s after the first attempt, or the delivery bound, whichever is first.
    var deadline: ClockReading? {
        let transmitted: ClockReading? =
            switch transmit {
            case .notAttempted: nil
            case .attempted(let since): since.advanced(by: SignallingTracker.transmitDeadline)
            }
        let bounded: ClockReading? =
            switch bound {
            case .transmitOnly: nil
            case .by(let instant): instant
            }
        return [transmitted, bounded].compactMap(\.self).min()
    }
}

/// Whether a send's transmit request was issued.
private enum TransmitState: Sendable, Equatable {
    /// Still waiting (lane, key shares, identity gate).
    case notAttempted
    /// First issued at this instant.
    case attempted(since: ClockReading)
}
