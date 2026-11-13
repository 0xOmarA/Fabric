package import FabricRuntime

/// The delivery facts the window's notices are drawn from (DESIGN.md 3.20.1): the board's delivery health, the delivery
/// health with the agent's registration problems merged in, every problem beside it, and the catch-up's progress.
///
/// ```swift
/// let facts = DeliveryNoticeFacts(health: .catchingUp(.slowLink), delivery: .catchingUp(.slowLink), problems: [], catchingUp: .slowLink)
/// ```
nonisolated package struct DeliveryNoticeFacts: Sendable, Equatable {
    /// The health board's delivery health, as the notifications pane words it with the agent's state beside it.
    package let health: DeliveryHealth
    /// The delivery health the window's card and lines show: the board's, or the agent's registration problem.
    package let delivery: DeliveryHealth
    /// Every delivery problem, the ones `delivery` hides included.
    package let problems: [DeliveryProblem]
    /// The catch-up's progress.
    package let catchingUp: CatchUpProgress?

    /// Nothing to tell: healthy, no problem, not catching up.
    package static let quiet = DeliveryNoticeFacts(health: .healthy, delivery: .healthy, problems: [], catchingUp: nil)

    /// Facts of their parts.
    package init(health: DeliveryHealth, delivery: DeliveryHealth, problems: [DeliveryProblem], catchingUp: CatchUpProgress?) {
        self.health = health
        self.delivery = delivery
        self.problems = problems
        self.catchingUp = catchingUp
    }
}

/// Holds the delivery facts the window's notices show (DESIGN.md 3.20.1), so no notice appears, changes or goes for a
/// moment: the card, the footer's lines, the notifications banner along the window's foot, the card's VoiceOver
/// announcement and the notifications pane's sentence all follow `shown`, never the board's latest reading.
///
/// New facts are shown once they have held for `settle`; facts already shown stay at least `minimumShown` before any
/// other facts replace them, nothing included. Facts that come and go within `settle` are never shown, however often
/// they come: a health that flips to catching up and back within a millisecond, as it did hundreds of times an hour on
/// the owner's account (2026-11-13), draws nothing and announces nothing. A pure value over continuous-clock instants:
/// its owner reads the facts into it and asks it again at the instant it names.
///
/// ```swift
/// var hold = DeliveryNoticeHold()
/// if let next = hold.read(facts, at: now) { wake(at: next) }   // `hold.shown` is what the window draws
/// ```
nonisolated package struct DeliveryNoticeHold: Sendable, Equatable {
    /// How long new facts must hold before they are shown.
    package static let settle: Duration = .seconds(2)
    /// How long shown facts stay at least, so a notice that appears can be read.
    package static let minimumShown: Duration = .seconds(5)

    /// The facts the notices show.
    package private(set) var shown = DeliveryNoticeFacts.quiet
    /// When `shown` was last shown, absent while nothing has been.
    private var shownSince: ContinuousClock.Instant?
    /// The facts last read.
    private var wanted = DeliveryNoticeFacts.quiet
    /// When `wanted` was first read without a change since, absent before the first read.
    private var wantedSince: ContinuousClock.Instant?

    /// A hold that shows nothing yet.
    package init() {}

    /// Takes `facts`, read at `now`, and decides what is shown; returns the instant at which to decide again
    /// (`decide(at:)`), absent while nothing waits to be shown.
    package mutating func read(_ facts: DeliveryNoticeFacts, at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        if facts != wanted || wantedSince == nil {
            wanted = facts
            wantedSince = now
        }
        return decide(at: now)
    }

    /// Shows the facts last read when they have held for `settle` and the shown ones have stayed `minimumShown`;
    /// returns the instant at which to decide again, absent while nothing waits.
    package mutating func decide(at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard wanted != shown, let since = wantedSince else {
            return nil
        }
        let held = since + Self.settle
        let read = shown == .quiet ? held : (shownSince.map { $0 + Self.minimumShown } ?? held)
        let due = max(held, read)
        guard now >= due else {
            return due
        }
        shown = wanted
        shownSince = now
        return nil
    }
}
