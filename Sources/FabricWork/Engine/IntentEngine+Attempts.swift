internal import FabricCore
internal import FabricStore
internal import os

/// Attempt resets of `IntentEngine` (backbone 4.6, attack R1-P11).
extension IntentEngine {
    /// Resets the attempts of live intents (acquisition: all; path recovery, a change of the primary interface and wake:
    /// those not reset in the last 60 s) in one bookkeeping transaction, and cuts their retry delays short, the pause
    /// after a connection failure on a satisfied path included, whose count is the local attempt (L-2: a message, a key
    /// share or a receipt waiting up to 60 or 300 s for a server that was out of reach goes at once when the network
    /// returns or changes, once, then falls back to its pace); `.ownershipLost` when fenced.
    /// Both triggers read the live rows from a snapshot: the engine keeps no copy of them between reconciles, since
    /// with thousands of live intents that copy stayed alive beside the next reconcile's rows (backbone 9.1).
    func resetAttempts(_ trigger: AttemptResetTrigger) async -> LoopProgress {
        let now = clock.elapsed()
        let rows: [IntentHeader]
        do {
            rows = try await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(IntentHeaderQuery.live, NoBindings())
            }.value
        } catch {
            return .proceed
        }
        var eligible: [IntentID] = []
        var resetting: [IntentID] = []
        for header in rows {
            guard case .known = kinds.compatibility(of: header) else {
                continue
            }
            switch (trigger, tracking[header.id]?.lastReset ?? .never) {
            case (.acquisition, _), (.recovery, .never):
                break
            case (.recovery, .at(let instant)):
                guard now - instant >= RetryPolicy.attemptResetInterval else {
                    continue
                }
            }
            eligible.append(header.id)
            if header.attempts > 0 {
                resetting.append(header.id)
            }
        }
        let reset = resetting
        let resetIDs = Set(reset)
        if let first = reset.first {
            do {
                _ = try await writer.write(.intent(first, TraceID.random()), context: context.context(on: time)) {
                    txn throws(StoreFailure) in
                    for id in reset {
                        try txn.execute(IntentRowStatement.resetAttempts, id.bytes, effect: .bookkeeping)
                    }
                }
            } catch .fenced {
                return .ownershipLost
            } catch {
                Log.intents.error("attempt reset not written: \(cases: error)")
                return .proceed
            }
        }
        for id in eligible {
            var entry = tracking[id] ?? IntentTracking()
            entry.lastReset = .at(now)
            if case .retrying(_, let action) = entry.activity, resetIDs.contains(id) || entry.connectionWait {
                entry.activity = .due(action)
                if entry.connectionWait {
                    entry.localAttempt = .first
                    entry.connectionWait = false
                }
            }
            tracking[id] = entry
        }
        return .proceed
    }
}

extension IntentEngine {
    /// Tries intent `id` again at once when it waits out a retry delay: its attempts are reset in a bookkeeping
    /// transaction, so a failure now backs off from the first step again, and it is due for the action it waited to
    /// retry. An intent that runs, waits for something else, or is not live is left as it is; `.ownershipLost` when
    /// fenced.
    func retryNow(_ id: IntentID) async -> LoopProgress {
        guard var entry = tracking[id], case .retrying(_, let action) = entry.activity else {
            return .proceed
        }
        do {
            _ = try await writer.write(.intent(id, TraceID.random()), context: context.context(on: time)) { txn throws(StoreFailure) in
                try txn.execute(IntentRowStatement.resetAttempts, id.bytes, effect: .bookkeeping)
            }
        } catch .fenced {
            return .ownershipLost
        } catch {
            Log.intents.error("a retry asked for now was not written: \(cases: error)")
            return .proceed
        }
        guard case .retrying = tracking[id]?.activity else {
            return .proceed
        }
        entry = tracking[id] ?? entry
        entry.activity = .due(action)
        entry.localAttempt = .first
        entry.connectionWait = false
        entry.lastReset = .at(clock.elapsed())
        tracking[id] = entry
        Log.intents.info("intent \(id, privacy: .public) tried again at once, as the person asked")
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
