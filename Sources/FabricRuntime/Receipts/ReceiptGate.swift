package import FabricCore

/// When the app may mark events read (PN 1.11.3, C5): the pure judgement of raw attention facts against a clock
/// reading.
///
/// A row is seen when the window is key and visible, the session active, the system-wide last input less than
/// 120 s before `now`, and the row has been at least half visible for 1 s (`AttentionFacts.isSeen`). The target of
/// a visible timeline is its newest seen row not sent by the user; own events are never targets, and the receipt
/// applies to the timeline the rows were displayed in, so thread events count only in the open thread view (the
/// main timeline shows a thread's root, never its replies). This file is on the read-evidence allowlist (lint L12):
/// it is the only place a `seen` proof is built, and only from facts that satisfied the predicate.
///
/// The gate also says when its answer can next change without a new fact, which `ReceiptGateDriver` sleeps until:
/// the earliest `visibleSince + 1 s` among rows still dwelling, `lastInput + 120 s`, and, while the window is key
/// and rows are unseen only because the user is idle, 5 s from now (the idle time is re-read then, so the first
/// input anywhere in the session marks the rows read within 5 s).
///
/// ```swift
/// let facts = published.refreshingLastInput(idle: idle.idleNow(), at: now)
/// let evaluation = ReceiptGate.evaluate(facts, at: now)
/// if case .event(let target) = evaluation.target { submit(target) }
/// ```
package enum ReceiptGate {
    /// How often the idle time is re-read while visible rows are unseen only because the user is idle.
    package static let idlePoll: Duration = .seconds(5)

    /// Judges `facts`, whose `lastInput` the caller already refreshed from `InputIdleSource`, at `now`.
    package static func evaluate(_ facts: AttentionFacts, at now: ContinuousClock.Instant) -> GateEvaluation {
        guard case .app(let app) = facts, case .showing(let timeline) = app.timeline, !timeline.rows.isEmpty else {
            return GateEvaluation(target: .none, wake: .onChange)
        }
        guard app.window == .keyAndVisible, app.session == .active else {
            return GateEvaluation(target: .none, wake: .onChange)
        }
        guard case .last(let input) = app.lastInput, now - input < AttentionFacts.seenInputRecency else {
            return GateEvaluation(target: .none, wake: .at(now + idlePoll))
        }
        let target = timeline.rows.last { row in row.authorship == .otherUser && facts.isSeen(row: row, at: now) }
        var wakes = [input + AttentionFacts.seenInputRecency]
        wakes += timeline.rows.compactMap { row in
            let dwelled = row.visibleSince + AttentionFacts.seenDwell
            return dwelled > now ? dwelled : nil
        }
        let wake = wakes.min().map(GateWake.at) ?? .onChange
        guard let target else {
            return GateEvaluation(target: .none, wake: wake)
        }
        let proof = SeenProof(event: target.event, thread: timeline.thread)
        return GateEvaluation(
            target: .event(
                ReceiptTarget(account: timeline.account, event: target.event, thread: timeline.thread, evidence: ReadEvidence(seen: proof))),
            wake: wake)
    }
}

/// What one evaluation found.
package struct GateEvaluation: Sendable, Equatable {
    /// The newest seen event not sent by the user, if any.
    package let target: SeenTarget
    /// When the answer can next change without a new fact.
    package let wake: GateWake
}

/// The seen target of an evaluation.
package enum SeenTarget: Sendable, Equatable {
    /// No row is seen (or every seen row is the user's own).
    case none
    /// This event may be receipted.
    case event(ReceiptTarget)
}

/// When to evaluate again without a new fact.
package enum GateWake: Sendable, Equatable {
    /// Only when a fact changes.
    case onChange
    /// At this instant of the continuous clock.
    case at(ContinuousClock.Instant)
}

/// One event the gate may receipt, with the evidence the receipt command must carry (PN 1.11.3).
package struct ReceiptTarget: Sendable, Equatable {
    /// The account whose timeline showed it.
    package let account: AccountKey
    /// The room and event.
    package let event: EventKey
    /// The timeline it was displayed in: `thread_id: "main"` or the thread's root.
    package let thread: ThreadSelection
    /// The seen proof.
    package let evidence: ReadEvidence
}
