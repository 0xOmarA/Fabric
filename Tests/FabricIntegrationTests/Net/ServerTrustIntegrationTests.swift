import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
@testable import FabricTestHarness
import Foundation
import Synchronization
import Testing

/// A test copy's own certificate authority over a real TLS handshake (`ServerTrust`, `FABRIC_SUITE_TRUST`, row B21's
/// identity server): a Python counterpart serves https on loopback with a certificate its authority signed, made now
/// for the run; the production transport, which trusts the system's settings alone, refuses that server, and a
/// transport given the authority reaches it at 127.0.0.1 and at localhost. Nothing reads or changes the Mac's trust
/// settings or a keychain.
struct ServerTrustIntegrationTests {
    /// One GET of `url` through `transport`: the answer's status, or how it failed.
    static func get(_ url: URL, through transport: URLSessionTransport) async -> Outcome {
        let observer = OutcomeObserver()
        let request = TransportRequest(
            method: .get, url: url, headers: [], authorization: .none, body: .none, session: .api, backstop: .none, destination: .memory)
        let handle = transport.start(request, observer: observer)
        return await withTaskCancellationHandler {
            await observer.outcome()
        } onCancel: {
            handle.cancel()
        }
    }

    /// The production transport refuses the loopback server of an authority the system does not know, and a
    /// transport given that authority reaches it, by address and by name.
    @Test func onlyATransportGivenTheAuthorityReachesItsLoopbackServer() async throws {
        // Arrange
        let peer = try await PythonPeer.launch(name: "tls-server", script: "net/tls_server.py")
        let served = try await peer.send("serve")
        let port = try served.decode(Int.self, at: "port")
        let authority = try served.decode(String.self, at: "authority")
        let production = URLSessionTransport(appVersion: "test")
        let trusting = URLSessionTransport(appVersion: "test", trust: try ServerTrust(loopbackAuthority: Data(authority.utf8)))
        let address = try #require(URL(string: "https://127.0.0.1:\(port)/_matrix/identity/v2"))
        let name = try #require(URL(string: "https://localhost:\(port)/_matrix/identity/v2"))

        // Act
        let refused = await Self.get(address, through: production)
        let reached = await Self.get(address, through: trusting)
        let reachedByName = await Self.get(name, through: trusting)

        // Assert
        #expect(refused == .tlsRefused)
        #expect(reached == .answered(200))
        #expect(reachedByName == .answered(200))
    }

    /// How one GET ended.
    enum Outcome: Equatable, Sendable {
        /// The server answered with this status.
        case answered(Int)
        /// The TLS handshake was refused (the server's certificate not trusted).
        case tlsRefused
        /// It failed some other way.
        case failed(String)
    }

    /// Records how one exchange ended and hands it to the one waiting caller.
    final class OutcomeObserver: TransportObserver {
        /// The outcome, once known, and the caller waiting for it.
        private let state = Mutex<(outcome: Outcome?, waiter: CheckedContinuation<Outcome, Never>?)>((nil, nil))

        func transportReceivedHead() {}

        func transportReceived(byteCount: Int) {}

        func transportSent(totalBytes: Int64) {}

        /// The exchange ended: its status, a TLS refusal, or another failure.
        func transportFinished(_ completion: TransportCompletion) {
            let outcome: Outcome =
                switch completion {
                case .response(let response): .answered(response.status)
                case .failed(.tls, _): .tlsRefused
                case .failed(let code, _): .failed("\(code)")
                case .cancelled: .failed("cancelled")
                }
            let waiter = state.withLock { state in
                state.outcome = outcome
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: outcome)
        }

        /// The outcome, once the exchange ended.
        func outcome() async -> Outcome {
            await withCheckedContinuation { continuation in
                let known = state.withLock { state in
                    if state.outcome == nil {
                        state.waiter = continuation
                    }
                    return state.outcome
                }
                if let known {
                    continuation.resume(returning: known)
                }
            }
        }
    }
}
