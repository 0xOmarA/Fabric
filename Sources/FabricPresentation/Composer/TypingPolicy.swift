/// When the composer sends typing notifications (ES 1.8.6 rule 11): on the first committed keystroke, again every
/// 20 s while the user keeps typing, and a stop on send or clear; never more than one notification per 4 s.
///
/// It is a value fed with `ContinuousClock` instants by the composer, so the keystroke path does no I/O and the
/// rules are tested without waiting.
///
/// ```swift
/// if case .send(let state) = policy.keystroke(at: .now) { submitTyping(state) }
/// ```
nonisolated package struct TypingPolicy: Sendable, Equatable {
    /// How often a continuing typer is announced again.
    package static let refresh = Duration.seconds(20)
    /// The least time between two notifications.
    package static let spacing = Duration.seconds(4)

    /// What was announced last.
    private var announced = TypingAnnouncement.none

    /// A policy that has announced nothing.
    package init() {}

    /// A committed keystroke at `now`.
    package mutating func keystroke(at now: ContinuousClock.Instant) -> TypingDecision {
        switch announced {
        case .none, .stopped:
            return announce(.typing, at: now)
        case .typing(let since) where now - since >= Self.refresh:
            return announce(.typing, at: now)
        case .typing:
            return .wait
        }
    }

    /// The message was sent or the composer cleared at `now`.
    package mutating func ended(at now: ContinuousClock.Instant) -> TypingDecision {
        guard case .typing(let since) = announced else {
            return .wait
        }
        guard now - since >= Self.spacing else {
            announced = .stopped(since)
            return .wait
        }
        announced = .stopped(now)
        return .send(.stopped)
    }

    /// Announces `state` at `now` unless the last notification is less than `spacing` old.
    private mutating func announce(_ state: TypingState, at now: ContinuousClock.Instant) -> TypingDecision {
        switch announced {
        case .typing(let last), .stopped(let last):
            guard now - last >= Self.spacing else {
                return .wait
            }
        case .none:
            break
        }
        announced = .typing(now)
        return .send(state)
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
    /// Stopped (announced or suppressed) at this instant.
    case stopped(ContinuousClock.Instant)
}
