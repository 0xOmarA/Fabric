import FabricAPI
import FabricCore

/// Admission (ES 1.3.1 steps 1 to 4): the gates every request passes before it may take a slot.
extension RequestCoordinator {
    /// Waits until `request` passes the connectivity gate, the stable-path hold, its operation's pause and its
    /// remote server's breaker, then answers it from the negative cache when a remembered failure covers it.
    /// Throws `.cancelled` when the caller is cancelled while waiting, and `.connectivity(.noPath)` at once
    /// for requests that must not wait offline.
    func admit(_ request: PreparedRequest) async throws(NetworkFailure) {
        while true {
            guard !Task.isCancelled else {
                throw .cancelled
            }
            let generation = signal.generation
            switch gate(request, now: clock.now) {
            case .admitted:
                if let key = request.negativeKey, let cached = negativeCache.cachedFailure(for: key, now: clock.now) {
                    throw cached
                }
                return
            case .fail(let failure):
                throw failure
            case .wait(let until):
                await waitForChange(since: generation, until: until)
            }
        }
    }

    /// The first gate that holds `request` at `now`, in the order of ES 1.3.1.
    private func gate(_ request: PreparedRequest, now: NetInstant) -> GateVerdict {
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
            return .admitted
        case .remoteServer(let server):
            switch breakers.admission(for: server) {
            case .admitted, .probe: return .admitted
            case .blocked(let until): return .wait(until: until)
            }
        }
    }

    /// Waits until the state changes or `until` passes (no deadline when `nil`), or the task is cancelled.
    func waitForChange(since generation: Int, until: NetInstant?) async {
        let signal = signal
        let clock = clock
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await signal.wait(since: generation) }
            if let until {
                group.addTask { try? await clock.sleep(until: until) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// How long the path must have been satisfied before a token refresh goes out (ES 1.3.7, EI 1.10).
    static let stablePathHold: Duration = .seconds(5)
}

/// What the gates say about a request now.
private enum GateVerdict {
    /// Every gate is open.
    case admitted
    /// The request fails at once.
    case fail(NetworkFailure)
    /// The request waits for a state change, or until the instant when one is known.
    case wait(until: NetInstant?)
}
