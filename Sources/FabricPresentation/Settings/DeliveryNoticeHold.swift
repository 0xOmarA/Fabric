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

/// Holds the facts a window notice shows (DESIGN.md 3.20.1), so no notice appears, changes or goes for a moment: the
/// delivery facts (`DeliveryNoticeHold`), whose card, footer lines, notifications banner, VoiceOver announcement and
/// notifications pane sentence all follow `shown`, never the board's latest reading, and the account's opening wait
/// (`OpeningWaitHold`), whose footer line follows it.
///
/// New facts are shown once they have held for `settle`; facts already shown stay at least `minimumShown` before any
/// other facts replace them, `quiet` included. Facts that come and go within `settle` are never shown, however often
/// they come: a health that flips to catching up and back within a millisecond, as it did hundreds of times an hour on
/// the owner's account (2026-11-13), draws nothing and announces nothing. A pure value over continuous-clock instants:
/// its owner reads the facts into it and asks it again at the instant it names.
///
/// ```swift
/// var hold = DeliveryNoticeHold()
/// if let next = hold.read(facts, at: now) { wake(at: next) }   // `hold.shown` is what the window draws
/// ```
nonisolated package struct NoticeHold<Facts: Sendable & Equatable>: Sendable, Equatable {
    /// The facts of nothing to show, shown at first.
    package let quiet: Facts
    /// How long new facts must hold before they are shown.
    package let settle: Duration
    /// How long shown facts stay at least, so a notice that appears can be read.
    package let minimumShown: Duration
    /// The facts the notices show.
    package private(set) var shown: Facts
    /// When `shown` was last shown, absent while nothing has been.
    private var shownSince: ContinuousClock.Instant?
    /// The facts last read.
    private var wanted: Facts
    /// When `wanted` was first read without a change since, absent before the first read.
    private var wantedSince: ContinuousClock.Instant?

    /// A hold that shows `quiet` until other facts held for `settle`, and keeps what it shows at least `minimumShown`.
    package init(quiet: Facts, settle: Duration, minimumShown: Duration) {
        self.quiet = quiet
        self.settle = settle
        self.minimumShown = minimumShown
        shown = quiet
        wanted = quiet
    }

    /// Takes `facts`, read at `now`, and decides what is shown; returns the instant at which to decide again
    /// (`decide(at:)`), absent while nothing waits to be shown.
    package mutating func read(_ facts: Facts, at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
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
        let held = since + settle
        let read = shown == quiet ? held : (shownSince.map { $0 + minimumShown } ?? held)
        let due = max(held, read)
        guard now >= due else {
            return due
        }
        shown = wanted
        shownSince = now
        return nil
    }
}

/// The hold of the window's delivery notices: shown after 2 s, kept at least 5 s.
package typealias DeliveryNoticeHold = NoticeHold<DeliveryNoticeFacts>

nonisolated extension NoticeHold where Facts == DeliveryNoticeFacts {
    /// How long new delivery facts must hold before they are shown.
    package static var settle: Duration { .seconds(2) }
    /// How long shown delivery facts stay at least.
    package static var minimumShown: Duration { .seconds(5) }

    /// A hold that shows nothing yet.
    package init() {
        self.init(quiet: .quiet, settle: Self.settle, minimumShown: Self.minimumShown)
    }
}

/// The hold of the account's opening wait (`HealthBanner.openingAccount`), true while the window shows it: the line
/// appears once the wait has lasted a full second and stays at least a second, so the few milliseconds between a sign-in
/// and this process opening the account never draw it for a frame.
package typealias OpeningWaitHold = NoticeHold<Bool>

nonisolated extension NoticeHold where Facts == Bool {
    /// How long the account must have waited to be opened before the line shows.
    package static var openingSettle: Duration { .seconds(1) }
    /// How long the line stays at least once shown.
    package static var openingMinimumShown: Duration { .seconds(1) }

    /// A hold that shows no opening wait yet.
    package static func openingWait() -> OpeningWaitHold {
        OpeningWaitHold(quiet: false, settle: openingSettle, minimumShown: openingMinimumShown)
    }
}
