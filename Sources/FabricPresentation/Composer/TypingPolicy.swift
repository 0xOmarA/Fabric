internal import FabricSync

/// When the composer sends typing notifications (ES 1.8.6 rule 11): a start on the first committed keystroke, a
/// refresh on the first keystroke 6 s after the last start, so a user who keeps typing is announced again before the
/// 10 s server timeout that start carried runs out (DC 12.1 `sync.typing`), and a stop on send or clear whenever a
/// start was sent. Starts are at most one per 4 s; the stop is never held back, so other clients stop showing the user
/// as typing when the message arrives rather than when the server's timeout runs out.
///
/// It is a value fed with `ContinuousClock` instants by the composer, so the keystroke path does no I/O and the
/// rules are tested without waiting.
///
/// ```swift
/// if case .send(let state) = policy.keystroke(at: .now) { submitTyping(state) }
/// ```
nonisolated package struct TypingPolicy: Sendable, Equatable {
    /// How long the server shows the user as typing after one start: the timeout DC sends with it.
    package static let serverTimeout = Duration.milliseconds(PublishTypingKind.serverTimeoutMilliseconds)
    /// How long before `serverTimeout` runs out a refresh is due: room for the keystroke that triggers it and for the
    /// request to reach the server through the outbox.
    package static let refreshLead = Duration.seconds(4)
    /// How often a continuing typer is announced again: before the last start's server timeout runs out.
    package static let refresh = serverTimeout - refreshLead
    /// The least time between a start and the notification before it.
    package static let spacing = Duration.seconds(4)

    /// What was announced last.
    private var announced = TypingAnnouncement.none

    /// A policy that has announced nothing.
    package init() {}

    /// A committed keystroke at `now`.
    package mutating func keystroke(at now: ContinuousClock.Instant) -> TypingDecision {
        switch announced {
        case .none:
            return start(at: now)
        case .stopped(let last):
            guard now - last >= Self.spacing else {
                return .wait
            }
            return start(at: now)
        case .typing(let since):
            guard now - since >= Self.refresh else {
                return .wait
            }
            return start(at: now)
        }
    }

    /// The message was sent or the composer cleared at `now`: a sent start is always followed by its stop, at once.
    package mutating func ended(at now: ContinuousClock.Instant) -> TypingDecision {
        guard case .typing = announced else {
            return .wait
        }
        announced = .stopped(now)
        return .send(.stopped)
    }

    /// Announces typing at `now`.
    private mutating func start(at now: ContinuousClock.Instant) -> TypingDecision {
        announced = .typing(now)
        return .send(.typing)
    }
}

/// What the policy decides for one event.
nonisolated package enum TypingDecision: Sendable, Equatable {
    /// Send this typing state now.
    case send(TypingState)
    /// Send nothing.
    case wait
}

/// A typing state sent to the server.
nonisolated package enum TypingState: Sendable, Equatable {
    /// The user is typing.
    case typing
    /// The user stopped.
    case stopped
}

/// What was announced last, and when.
nonisolated private enum TypingAnnouncement: Sendable, Equatable {
    /// Nothing yet.
    case none
    /// Typing, announced at this instant.
    case typing(ContinuousClock.Instant)
    /// Stopped, announced at this instant.
    case stopped(ContinuousClock.Instant)
}
