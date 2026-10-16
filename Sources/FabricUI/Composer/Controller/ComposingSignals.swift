package import FabricCore
package import FabricPresentation

/// When the composer tells others that the user composes (ES 1.8.6 rule 11): typing notifications by
/// FabricPresentation's `TypingPolicy` (first committed keystroke, a refresh 6 s after the last start so it lands
/// before DC's 10 s server timeout, starts at most one per 4 s, and a stop at once on send or clear), and one "started composing in room R" signal per room per 30 s for EI's key pre-sharing, never per key
/// event (PERF-04).
///
/// It is a value fed with instants, so the keystroke path does no I/O and its rules are tested without waiting.
///
/// ```swift
/// for signal in signals.keystroke(at: .now) { sink.deliver(signal, in: room) }
/// ```
nonisolated package struct ComposingSignals: Sendable {
    /// The least time between two "started composing" signals of one room.
    package static let composingSpacing = Duration.seconds(30)

    /// The typing notifications' rules.
    private var typing = TypingPolicy()
    /// When "started composing" was last signalled.
    private var lastComposing: ContinuousClock.Instant?

    /// Signals that have sent nothing.
    package init() {}

    /// A committed keystroke that leaves text in the composer at `now`.
    package mutating func keystroke(at now: ContinuousClock.Instant) -> [ComposingSignal] {
        var signals: [ComposingSignal] = []
        if case .send(let state) = typing.keystroke(at: now) {
            signals.append(.typing(state))
        }
        if lastComposing.map({ now - $0 >= Self.composingSpacing }) ?? true {
            lastComposing = now
            signals.append(.startedComposing)
        }
        return signals
    }

    /// The message was sent or the composer cleared at `now`.
    package mutating func ended(at now: ContinuousClock.Instant) -> [ComposingSignal] {
        guard case .send(let state) = typing.ended(at: now) else {
            return []
        }
        return [.typing(state)]
    }
}

/// One signal of composing.
nonisolated package enum ComposingSignal: Sendable, Equatable {
    /// A typing notification of this state.
    case typing(TypingState)
    /// The user started composing in the room (EI pre-shares the room key).
    case startedComposing
}

/// Where composing signals go: a best-effort typing command of DC and EI's pre-share hint, wired by the composition
/// root.
package protocol ComposingSignalSink: AnyObject {
    /// Delivers `signal` for `room`.
    func deliver(_ signal: ComposingSignal, in room: RoomId)
}
