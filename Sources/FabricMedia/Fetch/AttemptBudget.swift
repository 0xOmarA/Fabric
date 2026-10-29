internal import FabricCore

/// The network attempts of one resource in the last hour of awake time, and when the next may run (ES 1.5.2).
///
/// At most five attempts per rolling hour, so a thumbnail that answers 500 is requested at most five times an
/// hour (C75); between attempts the delay doubles from 2 s up to 5 minutes. A network epoch (wake, path
/// change) forgets the attempts, so images that failed overnight load right after wake (MEDIA-03).
struct AttemptBudget: Equatable {
    /// Attempts allowed per window.
    static let limit = 5
    /// The rolling window.
    static let window = Duration.seconds(3_600)
    /// The delay after the first failure.
    static let firstDelay = Duration.seconds(2)
    /// The longest delay between two attempts.
    static let longestDelay = Duration.seconds(300)

    /// The instants of the attempts still inside the window, oldest first.
    private(set) var attempts: [ClockReading] = []

    /// Whether another attempt may start at `now`, and if not, when.
    func admission(at now: ClockReading) -> AttemptAdmission {
        let recent = attempts.filter { now < $0.advanced(by: Self.window) }
        guard recent.count >= Self.limit, let oldest = recent.first else {
            return .now
        }
        return .after(oldest.advanced(by: Self.window))
    }

    /// Records an attempt starting at `now`, dropping attempts older than the window.
    mutating func record(at now: ClockReading) {
        attempts = attempts.filter { now < $0.advanced(by: Self.window) } + [now]
    }

    /// When a failed attempt may be retried: after the doubling delay, but never before the window has room.
    func retryInstant(after now: ClockReading) -> ClockReading {
        let failures = max(attempts.filter { now < $0.advanced(by: Self.window) }.count, 1)
        let doubling = (1..<failures).reduce(Self.firstDelay) { delay, _ in min(delay * 2, Self.longestDelay) }
        let backoff = now.advanced(by: doubling)
        switch admission(at: backoff) {
        case .now: return backoff
        case .after(let reopening): return max(backoff, reopening)
        }
    }

    /// Forgets every attempt (a network epoch).
    mutating func reset() {
        attempts = []
    }
}

/// Whether an attempt may start.
enum AttemptAdmission: Equatable {
    /// Now.
    case now
    /// Not before this instant.
    case after(ClockReading)
}
