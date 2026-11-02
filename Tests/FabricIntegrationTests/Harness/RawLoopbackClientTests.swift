import FabricTestScratchTesting
import Foundation
import Testing

import FabricTestHarness

/// Self-tests of the raw loopback clients of the harness, `StrayRequest` and the upload of `RawUpload`, on the port
/// that broke them while they ran on Network.framework: a former peer port (`FormerPeerPort`), to which that framework
/// refuses this process every connection with `EADDRINUSE`. A request there reaches a server that listens, and ends
/// without an answer as soon as its connect is refused when nothing does. Neither client has a deadline: each is a
/// pending wait of its own while it waits (the stray's is checked by the fault proxy's black-hole test, the upload's
/// here, behind the same black hole).
@Suite(.scratchDirectory) struct RawLoopbackClientTests {
    /// A stray to a former peer port nothing listens on ends without an answer once its connect is refused, and its
    /// wait is over when it returned.
    @Test func strayToAFormerPeerPortNothingListensOnEndsWithoutAnAnswer() async throws {
        // Arrange
        let former = try await FormerPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let stray = await StrayRequest.send(path: "/stray-to-a-closed-port", authority: "127.0.0.1:\(former.port)", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        former.listener.stop()

        // Assert
        #expect(stray == .noAnswer)
        #expect(waitsAfter.isEmpty)
    }

    /// An upload to a server listening on a former peer port reaches it once, whole, and gets its answer, and the
    /// upload's wait is over when it returned.
    @Test func uploadToAFormerPeerPortIsSentOnceWholeAndAnswered() async throws {
        // Arrange
        let former = try await FormerPeerPort.make()
        let upstream = try await CannedUpstream.start(
            routes: [CannedRoute(method: .post, path: "/upload", response: CannedResponse(status: 413))], on: former.port)
        let port = try #require(upstream.url.port)

        // Act
        let upload = await RawUpload.send(path: "/upload", bodyBytes: 64, token: "token-of-the-upload", to: upstream.url)
        let logged = upstream.requests
        let waitsAfter = LoopbackWaits.naming(port: port)
        upstream.stop()
        former.listener.stop()

        // Assert
        #expect(port == Int(former.port))
        #expect(upload == .answered(status: 413))
        #expect(logged.map(\.method) == ["POST"])
        #expect(logged.map(\.path) == ["/upload"])
        #expect(logged.map(\.body) == [[UInt8](repeating: 0, count: 64)])
        #expect(logged.map { $0.headers["authorization"] } == ["Bearer token-of-the-upload"])
        #expect(waitsAfter.isEmpty)
    }

    /// An upload to a former peer port nothing listens on ends without an answer once its connect is refused, and its
    /// wait is over when it returned.
    @Test func uploadToAFormerPeerPortNothingListensOnEndsWithoutAnAnswer() async throws {
        // Arrange
        let former = try await FormerPeerPort.make()
        let url = try #require(URL(string: "http://127.0.0.1:\(former.port)"))

        // Act
        let upload = await RawUpload.send(path: "/upload-to-a-closed-port", bodyBytes: 64, token: "token-of-the-upload", to: url)
        let waitsAfter = LoopbackWaits.naming(port: Int(former.port))
        former.listener.stop()

        // Assert
        #expect(upload == .noAnswer)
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

/// A free loopback port that a connection accepted by a listener of this process came from: a client left from it to
/// reach a canned upstream, which answered and closed first, and the client then reset its end, so nothing holds the
/// port. Network.framework refuses every connection of this process to such a port with `EADDRINUSE`, whether or not
/// a server listens there, which is how the canned upstream's stray tests flaked once the kernel recycled such a port
/// for their upstream.
struct FormerPeerPort: Sendable {
    /// The free port.
    let port: UInt16
    /// The upstream that accepted the connection from the port; the test stops it when it is done.
    let listener: CannedUpstream

    /// Sends a request from a port the kernel picks to a new canned upstream and frees the port once it was answered.
    static func make() async throws -> FormerPeerPort {
        let listener = try await CannedUpstream.start()
        let target = try #require(listener.url.port.flatMap { UInt16(exactly: $0) })
        let request = Array("GET /from-the-former-peer-port HTTP/1.1\r\nHost: 127.0.0.1:\(target)\r\nConnection: close\r\n\r\n".utf8)
        let sent = await withCheckedContinuation { (continuation: CheckedContinuation<(port: UInt16, answer: [UInt8])?, Never>) in
            DispatchQueue(label: "fabric.former-peer-port").async {
                guard let connection = LoopbackConnection(port: target) else {
                    continuation.resume(returning: nil)
                    return
                }
                let answer = connection.exchange(sending: request)
                connection.reset()
                continuation.resume(returning: (connection.localPort, answer))
            }
        }
        let peer = try #require(sent)
        try #require(String(decoding: peer.answer.prefix(12), as: UTF8.self) == "HTTP/1.1 404")
        try #require(listener.requests.map(\.path) == ["/from-the-former-peer-port"])
        return FormerPeerPort(port: peer.port, listener: listener)
    }
}
