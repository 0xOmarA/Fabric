internal import FabricCore
internal import FabricStore
internal import os

/// Attempt resets of `IntentEngine` (backbone 4.6, attack R1-P11).
extension IntentEngine {
    /// Resets the attempts of live intents (acquisition: all; path recovery and wake: those not reset in the
    /// last 60 s) in one bookkeeping transaction, and cuts their retry delays short; `.ownershipLost` when fenced.
    func resetAttempts(_ trigger: AttemptResetTrigger) async -> LoopProgress {
        let now = clock.elapsed()
        let rows: [IntentHeader]
        switch trigger {
        case .recovery:
            rows = lastLive
        case .acquisition:
            do {
                rows = try await readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(IntentHeaderQuery.live, NoBindings())
                }.value
            } catch {
                return .proceed
            }
        }
        let known = rows.filter { header in
            guard case .known = kinds.compatibility(of: header) else { return false }
            return true
        }
        let eligible = known.filter { header in
            switch (trigger, tracking[header.id]?.lastReset ?? .never) {
            case (.acquisition, _), (.recovery, .never): return true
            case (.recovery, .at(let instant)): return now - instant >= RetryPolicy.attemptResetInterval
            }
        }
        let reset = eligible.filter { $0.attempts > 0 }.map(\.id)
        let resetIDs = Set(reset)
        if let first = reset.first {
            do {
                _ = try await writer.write(.intent(first, TraceID.random()), context: context.context()) {
                    txn throws(StoreFailure) in
                    for id in reset {
                        try txn.execute(IntentRowStatement.resetAttempts, id.bytes, effect: .bookkeeping)
                    }
                }
            } catch .fenced {
                return .ownershipLost
            } catch {
                Log.intents.error("attempt reset not written: \(String(describing: error), privacy: .public)")
                return .proceed
            }
        }
        for header in eligible {
            var entry = tracking[header.id] ?? IntentTracking()
            entry.lastReset = .at(now)
            if case .retrying(_, let action) = entry.activity, resetIDs.contains(header.id) {
                entry.activity = .due(action)
            }
            tracking[header.id] = entry
        }
        return .proceed
    }
}

/// What makes the engine reset attempts (backbone 4.6).
enum AttemptResetTrigger: Sendable {
    /// Ownership acquisition: every live intent, once.
    case acquisition
    /// A satisfied path after an unsatisfied one, or a wake: intents not reset in the last 60 s.
    case recovery
}
