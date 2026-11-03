import FabricTestScratchTesting
import Foundation
import Testing

import FabricTestHarness

/// Self-tests of the raw loopback clients of the harness, `StrayRequest` and the upload of `RawUpload`, on their own
/// transport (`LoopbackConnection`). Once a Network.framework listener of a process has accepted a connection that
/// came from port P, that framework fails every connection of the process to `127.0.0.1:P` with `EADDRINUSE`, for
/// minutes and whether or not anything listens there, and the kernel's recycled ports made such a former peer port the
/// port of a canned upstream often enough that its stray tests flaked. The kernel's own connect is not affected: on a
/// former peer port nothing listens on (`ClosedPeerPort`) it is refused at once. Neither client has a deadline: each
/// is a pending wait of its own while it waits (the stray's is checked by the fault proxy's black-hole test, the
/// upload's here, behind the same black hole).
@Suite(.scratchDirectory) struct RawLoopbackClientTests {
    /// A stray to a former peer port nothing listens on is refused at once by the kernel's one connect, where
    /// Network.framework would wait with `EADDRINUSE`, and its wait is over when it returned.
    @Test func strayToAFormerPeerPortNothingListensOnIsRefusedAtOnce() async throws {
        // Arrange
        let former = try await ClosedPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let stray = await StrayRequest.send(path: "/stray-to-a-former-peer-port", authority: "127.0.0.1:\(former.port)", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        former.listener.stop()

        // Assert
        #expect(stray == .refused)
        #expect(waitsAfter.isEmpty)
    }

    /// An upload to a former peer port nothing listens on is refused at once by the kernel's one connect, where
    /// Network.framework would wait with `EADDRINUSE`, and its wait is over when it returned.
    @Test func uploadToAFormerPeerPortNothingListensOnIsRefusedAtOnce() async throws {
        // Arrange
        let former = try await ClosedPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let upload = await RawUpload.send(path: "/upload-to-a-former-peer-port", bodyBytes: 64, token: "token-of-the-upload", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        former.listener.stop()

        // Assert
        #expect(upload == .refused)
        #expect(waitsAfter.isEmpty)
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
/// from, made the way the canned upstream's stray tests met one: a client on a port the kernel picks sends one request
/// to a new canned upstream (an `NWListener`), which answers and closes, and the client then resets its end, so no
/// socket holds the port. Nothing binds the port again: a listener asking for a port just freed is itself refused with
/// `EADDRINUSE` at times.
private struct ClosedPeerPort {
    /// The port.
    let port: UInt16
    /// The upstream that accepted the connection from the port; the test stops it when it is done.
    let listener: CannedUpstream

    /// Sends a request from a port the kernel picks to a new canned upstream and frees the port once it was answered.
    /// The wait for the answer has no deadline and is a pending wait (`PendingWaits`).
    static func make() async throws -> ClosedPeerPort {
        let listener = try await CannedUpstream.start()
        let target = try #require(listener.url.port.flatMap { UInt16(exactly: $0) })
        let path = "/from-the-port-to-close"
        let request = Array("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(target)\r\nConnection: close\r\n\r\n".utf8)
        let queue = DispatchQueue(label: "fabric.closed-peer-port")
        let sent = await PendingWaits.shared.awaiting("127.0.0.1:\(target) to answer GET \(path) from the port to close") {
            await withCheckedContinuation { (continuation: CheckedContinuation<(port: UInt16, answer: [UInt8])?, Never>) in
                queue.async {
                    guard case .open(let connection) = LoopbackConnection.connect(to: target) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let answer = connection.exchange(sending: request)
                    connection.reset()
                    continuation.resume(returning: (connection.localPort, answer))
                }
            }
        }
        let peer = try #require(sent)
        try #require(String(decoding: peer.answer.prefix(12), as: UTF8.self) == "HTTP/1.1 404")
        try #require(listener.requests.map(\.path) == [path])
        return ClosedPeerPort(port: peer.port, listener: listener)
    }
}
