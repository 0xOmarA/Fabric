internal import Foundation
internal import Network
internal import Synchronization

/// Finds a free loopback TCP port by binding port 0 with Network.framework and releasing it again.
///
/// Used by variants that must know their URL before the server starts (`Listening.reserved`, OAuth). The port
/// is free when this returns and only the caller's retry (ES 1.13.1: up to three attempts on a bind error)
/// covers another process taking it in between.
package enum PortReservation {
    /// Binds `127.0.0.1:0`, reads the assigned port and closes the listener before returning.
    package static func reserve() async throws(HarnessFailure) -> UInt16 {
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener: NWListener
            do {
                listener = try NWListener(using: parameters)
            } catch {
                /* NWListener(using:) throws NWError, whose text is the reason. */
                continuation.resume(returning: .failed("\(error)"))
                return
            }
            let resolution = Resolution(continuation: continuation)
            listener.newConnectionHandler = { $0.cancel() }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else {
                        resolution.finish(.failed("the listener has no port"))
                        listener.cancel()
                        return
                    }
                    resolution.stash(.reserved(port))
                    listener.cancel()
                case .failed(let error):
                    resolution.finish(.failed("\(error)"))
                    listener.cancel()
                case .cancelled:
                    resolution.finishStashed()
                case .setup, .waiting:
                    break
                @unknown default:
                    break
                }
            }
            listener.start(queue: .global())
        }
        switch outcome {
        case .reserved(let port): return port
        case .failed(let reason): throw .portUnavailable(reason: reason)
        }
    }

    /// What the listener did.
    private enum Outcome: Sendable {
        /// A port that was bound and is now released.
        case reserved(UInt16)
        /// The listener failed.
        case failed(String)
    }

    /// Hands the outcome to the continuation exactly once, after the listener reported `.cancelled` so the
    /// port is really closed when the caller learns of it.
    private final class Resolution: Sendable {
        /// The continuation and the outcome waiting for the cancel notification.
        private let state: Mutex<State>

        /// Wraps the continuation.
        init(continuation: CheckedContinuation<Outcome, Never>) {
            state = Mutex(State(continuation: continuation, stashed: nil))
        }

        /// Remembers the outcome until the listener is cancelled.
        func stash(_ outcome: Outcome) {
            state.withLock { $0.stashed = outcome }
        }

        /// Resumes with `outcome` now.
        func finish(_ outcome: Outcome) {
            state.withLock { state in
                state.continuation?.resume(returning: outcome)
                state.continuation = nil
            }
        }

        /// Resumes with the stashed outcome, or with a failure when the listener ended without one.
        func finishStashed() {
            state.withLock { state in
                state.continuation?.resume(returning: state.stashed ?? .failed("the listener was cancelled"))
                state.continuation = nil
            }
        }

        /// The pending continuation and the stashed outcome.
        private struct State {
            /// Nil once resumed.
            var continuation: CheckedContinuation<Outcome, Never>?
            /// The outcome awaiting the cancel notification.
            var stashed: Outcome?
        }
    }
}
