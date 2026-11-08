import FabricAPI
import FabricCore

/// Admission (ES 1.3.1 steps 1 to 4): the gates every request passes before it may take a slot.
extension RequestCoordinator {
    /// Waits until `request` passes the connectivity gate, the stable-path hold, its operation's pause and its
    /// remote server's breaker, then answers it from the negative cache when a remembered failure covers it.
    /// Throws `.cancelled` when the caller is cancelled while waiting, and `.connectivity(.noPath)` at once
    /// for requests that must not wait offline. Returns how the request passed its breaker, which the
    /// exchange it starts reports with its outcome.
    func admit(_ request: PreparedRequest) async throws(NetworkFailure) -> BreakerClearance {
        while true {
            guard !Task.isCancelled else {
                throw .cancelled
            }
            let generation = signal.generation
            switch gate(request, now: clock.now) {
            case .admitted(let clearance):
                if let key = request.negativeKey, let cached = negativeCache.cachedFailure(for: key, now: clock.now) {
                    throw cached
                }
                return clearance
            case .fail(let failure):
                throw failure
            case .wait(let until):
                admissionWaiters.opened()
                await waitForChange(since: generation, until: until)
                admissionWaiters.closed()
            }
        }
    }

    /// The first gate that holds `request` at `now`, in the order of ES 1.3.1.
    private func gate(_ request: PreparedRequest, now: ClockReading) -> GateVerdict {
        switch (debouncer.path.condition, request.options.whenOffline) {
        case (.unsatisfied, .failImmediately):
            return .fail(.connectivity(.noPath))
        case (.unsatisfied, .waitForPath):
            return .wait(until: nil)
        case (.satisfied, _):
            break
        }
        if request.pathRule == .requireStablePath {
            switch debouncer.pathStable(for: Self.stablePathHold, now: now) {
            case .stable: break
            case .settling(let until): return .wait(until: until)
            case .unsatisfied: return .wait(until: nil)
            }
        }
        if let pausedUntil = pauses.activePause(of: request.operation, for: request.scope, now: now) {
            return .wait(until: pausedUntil)
        }
        switch request.options.dependency {
        case .homeserverOnly:
            return .admitted(.homeserverOnly)
        case .remoteServer(let server):
            switch breakers.admission(for: server) {
            case .admitted: return .admitted(.remoteServer(server, .regular))
            case .probe: return .admitted(.remoteServer(server, .probe))
            case .blocked(let until): return .wait(until: until)
            }
        }
    }

    /// Waits until the state changes or `until` passes (no deadline when `nil`), or the task is cancelled. Both are
    /// tracked waits (backbone 3.7): the signal alone, or the race of `OpenedClock.wait(until:or:since:)`.
    func waitForChange(since generation: Int, until: ClockReading?) async {
        guard let until else {
            await signal.wait(since: generation)
            return
        }
        _ = await clock.wait(until: until, or: signal, since: generation)
    }

    /// How long the path must have been satisfied before a token refresh goes out (ES 1.3.7, EI 1.10).
    static let stablePathHold: Duration = .seconds(5)
}

/// How an admitted request passed the remote-server breaker, kept with the exchange it starts so the outcome
/// of that exchange reaches the breaker once, with the pass it was admitted on (ES 1.3.5).
enum BreakerClearance: Sendable {
    /// The request depends on the homeserver only; no breaker hears its outcome.
    case homeserverOnly
    /// The request depends on the server and passed its breaker as a regular request or as the probe.
    case remoteServer(ServerName, BreakerPass)
}

/// What the gates say about a request now.
private enum GateVerdict {
    /// Every gate is open; the request passed the breaker as described.
    case admitted(BreakerClearance)
    /// The request fails at once.
    case fail(NetworkFailure)
    /// The request waits for a state change, or until the instant when one is known.
    case wait(until: ClockReading?)
}
