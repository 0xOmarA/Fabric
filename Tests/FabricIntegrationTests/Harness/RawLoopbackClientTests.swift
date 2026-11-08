import FabricTestScratchTesting
import Foundation
import Network
import Synchronization
import Testing

import FabricTestHarness

/// Self-tests of the raw loopback clients of the harness, `StrayRequest` and the upload of `RawUpload`, on their own
/// transport (`LoopbackConnection`). Once a Network.framework listener of a process has accepted a connection that
/// came from port P, that framework fails every connection of the process to `127.0.0.1:P` with `EADDRINUSE`, for
/// minutes and whether or not anything listens there, and the kernel's recycled ports made such a former peer port the
/// port of a canned upstream often enough that its stray tests flaked. The kernel's own connect is not affected: on a
/// former peer port nothing listens on (`ClosedPeerPort`) it is refused at once. The client of the connection from that
/// port keeps its end open until the test is done, so no listener another test starts is given the port in between:
/// Network.framework hands its listeners ports from a counter of its own, apart from the kernel's for connects, and a
/// listener once got such a port freed a moment before the stray and answered the stray 421. Neither client has a
/// deadline: each is a pending wait of its own while it waits (the stray's is checked by the fault proxy's black-hole
/// test, the upload's here, behind the same black hole).
@Suite(.scratchDirectory) struct RawLoopbackClientTests {
    /// A stray to a former peer port that its client still holds and nothing listens on is refused at once by the
    /// kernel's one connect, where Network.framework would wait with `EADDRINUSE`, and its wait is over when it
    /// returned; a listener of this process naming the port is refused with `EADDRINUSE` after the stray as well.
    @Test func strayToAFormerPeerPortItsClientStillHoldsIsRefusedAtOnce() async throws {
        // Arrange
        let former = try await ClosedPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let stray = await StrayRequest.send(path: "/stray-to-a-former-peer-port", authority: "127.0.0.1:\(former.port)", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        let claim = try await former.listenerNamingThePort()
        former.release()

        // Assert
        #expect(stray == .refused)
        #expect(waitsAfter.isEmpty)
        #expect(claim == .refused(.EADDRINUSE))
    }

    /// An upload to a former peer port nothing listens on is refused at once by the kernel's one connect, where
    /// Network.framework would wait with `EADDRINUSE`, and its wait is over when it returned; its client still holds
    /// the port, so a listener of this process naming it is refused with `EADDRINUSE` after the upload.
    @Test func uploadToAFormerPeerPortNothingListensOnIsRefusedAtOnce() async throws {
        // Arrange
        let former = try await ClosedPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let upload = await RawUpload.send(path: "/upload-to-a-former-peer-port", bodyBytes: 64, token: "token-of-the-upload", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        let claim = try await former.listenerNamingThePort()
        former.release()

        // Assert
        #expect(upload == .refused)
        #expect(waitsAfter.isEmpty)
        #expect(claim == .refused(.EADDRINUSE))
    }

    /// An upload reaches the server once, whole and authenticated, and gets the server's answer; its wait is over when
    /// it returned.
    @Test func uploadReachesTheServerOnceWholeAndGetsItsAnswer() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(
            routes: [CannedRoute(method: .post, path: "/upload", response: CannedResponse(status: 413))])
        let port = try #require(upstream.url.port)

        // Act
        let upload = await RawUpload.send(path: "/upload", bodyBytes: 64, token: "token-of-the-upload", to: upstream.url)
        let logged = upstream.requests
        let waitsAfter = LoopbackWaits.naming(port: port)
        upstream.stop()

        // Assert
        #expect(upload == .answered(status: 413))
        #expect(logged.map(\.method) == ["POST"])
        #expect(logged.map(\.path) == ["/upload"])
        #expect(logged.map(\.body) == [[UInt8](repeating: 0, count: 64)])
        #expect(logged.map { $0.headers["authorization"] } == ["Bearer token-of-the-upload"])
        #expect(waitsAfter.isEmpty)
    }

    /// An upload the fault proxy black-holes is a pending wait of its own for as long as it is swallowed, and closing
    /// the listener ends it without an answer and ends the wait; the upstream never saw it.
    @Test func uploadIsAPendingWaitOfItsOwnUntilTheListenerSwallowingItCloses() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let url = fixture.proxy.url
            let port = try #require(url.port)
            try await fixture.proxy.addRule(.exactPath("/upload-hole"), .blackHole)
            let upload = Task { await RawUpload.send(path: "/upload-hole", bodyBytes: 64, token: "token-of-the-upload", to: url) }
            _ = try await fixture.proxy.awaitPending(.blackHoles, .exactly(1))

            // Act
            let waitsWhileSwallowed = LoopbackWaits.naming(port: port)
            let cancelled = try await fixture.proxy.close()
            let outcome = await upload.value
            let waitsAfter = LoopbackWaits.naming(port: port)

            // Assert
            #expect(waitsWhileSwallowed == ["127.0.0.1:\(port) to answer the upload POST /upload-hole"])
            #expect(cancelled == 1)
            #expect(outcome == .noAnswer)
            #expect(waitsAfter.isEmpty)
            #expect(fixture.upstream.requests.isEmpty)
        }
    }
}

/// The pending waits of the raw loopback clients that name a server's port.
enum LoopbackWaits {
    /// The pending waits naming `127.0.0.1:<port>`, in the order they began.
    static func naming(port: Int) -> [String] {
        PendingWaits.shared.pending.map(\.awaits).filter { $0.hasPrefix("127.0.0.1:\(port) ") }
    }
}

/// A loopback port nothing listens on that a connection accepted by a Network.framework listener of this process came
/// from, made the way the canned upstream's stray tests met one, and held until `release()`: a client on a port the
/// kernel picks sends one request to a new canned upstream (an `NWListener`), which answers and closes its end, and
/// the client keeps its own end open. Its socket, connected to the upstream's closed end, holds the port: a connect to
/// the port finds no socket listening on it or bound to it without a connection, and the kernel refuses it at once; the kernel gives the port
/// to no ephemeral bind, a Network.framework listener's or a BSD socket's, with `SO_REUSEADDR` or `SO_REUSEPORT` or
/// without; and a Network.framework listener that names the port fails with `EADDRINUSE` (`listenerNamingThePort()`).
/// Only a BSD socket naming the port itself with `SO_REUSEADDR` or `SO_REUSEPORT` could still bind it. The port is
/// never freed and bound again, and a socket only bound to it, which would hold it too, is not enough: the kernel
/// drops a connect to a bound port nothing listens on, and the connect waits instead of being refused.
private struct ClosedPeerPort {
    /// The port.
    let port: UInt16
    /// The client's end of the connection from the port; it holds the port until `release()` resets it.
    private let client: LoopbackConnection
    /// The upstream that accepted the connection from the port; `release()` stops it.
    private let listener: CannedUpstream

    /// Sends a request from a port the kernel picks to a new canned upstream and holds the port once it was answered
    /// and the upstream closed its end. The wait for the answer has no deadline and is a pending wait (`PendingWaits`).
    static func make() async throws -> ClosedPeerPort {
        let listener = try await CannedUpstream.start()
        let target = try #require(listener.url.port.flatMap { UInt16(exactly: $0) })
        let path = "/from-the-port-to-hold"
        let request = Array("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(target)\r\nConnection: close\r\n\r\n".utf8)
        let queue = DispatchQueue(label: "fabric.closed-peer-port")
        let sent = await PendingWaits.shared.awaiting("127.0.0.1:\(target) to answer GET \(path) from the port to hold") {
            await withCheckedContinuation { (continuation: CheckedContinuation<HeldExchange?, Never>) in
                queue.async {
                    guard case .open(let connection) = LoopbackConnection.connect(to: target) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let answer = connection.exchange(sending: request)
                    continuation.resume(returning: HeldExchange(client: connection, answer: answer))
                }
            }
        }
        let held = try #require(sent)
        try #require(String(decoding: held.answer.prefix(12), as: UTF8.self) == "HTTP/1.1 404")
        try #require(listener.requests.map(\.path) == [path])
        return ClosedPeerPort(port: held.client.localPort, client: held.client, listener: listener)
    }

    /// What a Network.framework listener of this process that asks for `127.0.0.1:<port>` gets; it is cancelled
    /// before this returns. The wait for its first state that decides it has no deadline and is a pending wait.
    func listenerNamingThePort() async throws -> PortClaim {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)))
        let claimant = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "fabric.closed-peer-port.claimant")
        let claim = await PendingWaits.shared.awaiting("a listener naming 127.0.0.1:\(port) to be bound or refused") {
            await withCheckedContinuation { (continuation: CheckedContinuation<PortClaim, Never>) in
                let once = ClaimOnce(continuation)
                claimant.newConnectionHandler = { $0.cancel() }
                claimant.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.resume(.bound)
                    case .failed(let error), .waiting(let error): once.resume(PortClaim(error))
                    case .cancelled: once.resume(.failed("the listener was cancelled"))
                    case .setup: break
                    @unknown default: break
                    }
                }
                claimant.start(queue: queue)
            }
        }
        claimant.cancel()
        return claim
    }

    /// Resets the client's end, so the port is free at once (no `TIME_WAIT`), and stops the upstream.
    func release() {
        client.reset()
        listener.stop()
    }
}

/// The client's end of the connection from the port to hold and the answer it read.
private struct HeldExchange {
    /// The client's end, still open.
    let client: LoopbackConnection
    /// The bytes received until the upstream closed its end.
    let answer: [UInt8]
}

/// What a listener asking for a held port got (`ClosedPeerPort.listenerNamingThePort()`).
private enum PortClaim: Equatable {
    /// It was bound to the port: nothing held it.
    case bound
    /// The bind was refused with this error.
    case refused(POSIXErrorCode)
    /// It failed otherwise, for this reason.
    case failed(String)

    /// The claim a listener's failure or wait shows.
    init(_ error: NWError) {
        if case .posix(let code) = error {
            self = .refused(code)
        } else {
            self = .failed("\(error)")
        }
    }
}

/// Resumes the claim wait once, with the first listener state that decides it.
private final class ClaimOnce: Sendable {
    /// The continuation until it was resumed.
    private let continuation: Mutex<CheckedContinuation<PortClaim, Never>?>

    /// Wraps `continuation`.
    init(_ continuation: CheckedContinuation<PortClaim, Never>) {
        self.continuation = Mutex(continuation)
    }

    /// Resumes with `claim` unless an earlier state did.
    func resume(_ claim: PortClaim) {
        continuation.withLock { pending in
            pending?.resume(returning: claim)
            pending = nil
        }
    }
}
