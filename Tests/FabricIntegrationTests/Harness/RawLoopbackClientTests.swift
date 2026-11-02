import Foundation
import Network
import Synchronization
import Testing

@testable import FabricTestHarness

/// Self-tests of the raw loopback clients of the harness, `StrayRequest` and the upload of `RawUpload`: which waiting
/// connects they restart (`WaitingConnect`), and that a request to a port nothing listens on ends at once without an
/// answer. Neither has a deadline, so a refused connect they restarted would repeat for good: every test's restart
/// hook ends the client on a restart it does not expect, which then fails the test instead of hanging it.
struct RawLoopbackClientTests {
    /// A waiting connect is restarted only while nothing was sent and only when its source address pair was in use; a
    /// refused connect, any other error and a connection that already sent its request end.
    @Test func waitingConnectRestartsOnlyAnUnsentConnectWhoseSourceAddressPairIsInUse() {
        // Arrange
        let ending: [NWError] = [
            .posix(.ECONNREFUSED), .posix(.ECONNRESET), .posix(.ETIMEDOUT), .posix(.ENETDOWN), .posix(.EADDRNOTAVAIL),
            .dns(-65_554), .tls(-9_806),
        ]

        // Act
        let unsentInUse = WaitingConnect(.posix(.EADDRINUSE), sent: false)
        let sentInUse = WaitingConnect(.posix(.EADDRINUSE), sent: true)
        let others = ending.map { WaitingConnect($0, sent: false) }
        let othersSent = ending.map { WaitingConnect($0, sent: true) }

        // Assert
        #expect(unsentInUse == .restart)
        #expect(sentInUse == .end)
        #expect(others == Array(repeating: .end, count: ending.count))
        #expect(othersSent == Array(repeating: .end, count: ending.count))
    }

    /// A stray to a loopback port nothing listens on ends without an answer as soon as its connect is refused: the
    /// refusal is never restarted, and the stray's wait is over once it returned.
    @Test func strayToAPortNothingListensOnEndsWithoutAnAnswerAndItsRefusalIsNeverRestarted() async throws {
        // Arrange
        let port = try await PortReservation.reserve()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let restarts = RefusedConnectRestarts()

        // Act
        let stray = await StrayRequest.send(
            path: "/stray-to-a-closed-port", authority: "127.0.0.1:\(port)", to: url, restarting: restarts.restarting)

        // Assert
        #expect(stray == .noAnswer)
        #expect(restarts.afterAnotherError.isEmpty)
        #expect(LoopbackWaits.naming(port: Int(port)).isEmpty)
    }

    /// An upload whose connect first finds its source port taken waits, is restarted once the port is free and is
    /// answered: the server got it once, whole, and while it waited it was a pending wait of its own.
    @Test func uploadFromATakenSourcePortIsRestartedSentOnceAndAnswered() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(routes: [
            CannedRoute(method: .post, path: "/upload", response: CannedResponse(status: 413))
        ])
        let port = try #require(upstream.url.port)
        let taken = try await TakenSourcePort.take(toward: port)

        // Act
        let upload = await RawUpload.send(
            path: "/upload", bodyBytes: 64, token: "token-of-the-upload", from: taken.port, to: upstream.url,
            restarting: taken.restarting)
        taken.release()
        let logged = upstream.requests
        let waitsAfter = LoopbackWaits.naming(port: port)
        upstream.stop()

        // Assert
        #expect(upload == .answered(status: 413))
        #expect(taken.errors.first == .posix(.EADDRINUSE))
        #expect(taken.errors.allSatisfy { $0 == .posix(.EADDRINUSE) })
        #expect(taken.waitsAtTheFirstRestart == ["127.0.0.1:\(port) to answer the upload POST /upload"])
        #expect(waitsAfter.isEmpty)
        #expect(logged.map(\.method) == ["POST"])
        #expect(logged.map(\.path) == ["/upload"])
        #expect(logged.map(\.body.count) == [64])
        #expect(logged.map { $0.headers["authorization"] } == ["Bearer token-of-the-upload"])
    }

    /// An upload to a loopback port nothing listens on ends without an answer as soon as its connect is refused: the
    /// refusal is never restarted, and the upload's wait is over once it returned.
    @Test func uploadToAPortNothingListensOnEndsWithoutAnAnswerAndItsRefusalIsNeverRestarted() async throws {
        // Arrange
        let port = try await PortReservation.reserve()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let restarts = RefusedConnectRestarts()

        // Act
        let upload = await RawUpload.send(
            path: "/upload-to-a-closed-port", bodyBytes: 64, token: "token-of-the-upload", to: url,
            restarting: restarts.restarting)

        // Assert
        #expect(upload == .noAnswer)
        #expect(restarts.afterAnotherError.isEmpty)
        #expect(LoopbackWaits.naming(port: Int(port)).isEmpty)
    }
}

/// The pending waits of the raw loopback clients that name a server's port.
enum LoopbackWaits {
    /// The pending waits naming `127.0.0.1:<port>`, in the order they began.
    static func naming(port: Int) -> [String] {
        PendingWaits.shared.pending.map(\.awaits).filter { $0.hasPrefix("127.0.0.1:\(port) ") }
    }
}

/// A loopback port a listener of its own holds, for a raw client (`StrayRequest`, `RawUpload`) to leave from, so the
/// client's connect finds its source address pair in use and waits (`EADDRINUSE`). The client's first restart frees
/// the port; each restart is recorded with its error, and the first also with the pending waits naming the client's
/// server then.
final class TakenSourcePort: Sendable {
    /// The taken port.
    let port: UInt16
    /// The listener holding the port until the first restart.
    private let occupant: CannedUpstream
    /// The loopback port of the client's server.
    private let server: Int
    /// What the restarts saw.
    private let seen = Mutex(SeenRestarts())

    /// A port held by a listener of its own.
    private init(port: UInt16, occupant: CannedUpstream, server: Int) {
        self.port = port
        self.occupant = occupant
        self.server = server
    }

    /// Takes a port for a client of the server at the loopback port `server`.
    static func take(toward server: Int) async throws -> TakenSourcePort {
        let occupant = try await CannedUpstream.start()
        let port = try #require(occupant.url.port.flatMap { UInt16(exactly: $0) })
        return TakenSourcePort(port: port, occupant: occupant, server: server)
    }

    /// The errors of the restarts so far, in order.
    var errors: [NWError] {
        seen.withLock { $0.errors }
    }

    /// The pending waits naming the server at the first restart; `nil` while there was none.
    var waitsAtTheFirstRestart: [String]? {
        seen.withLock { $0.waitsAtTheFirst }
    }

    /// The client's restart hook: records the restart, frees the port and lets the restart go on.
    func restarting(_ error: NWError) -> Bool {
        let waits = LoopbackWaits.naming(port: server)
        seen.withLock { seen in
            seen.errors.append(error)
            seen.waitsAtTheFirst = seen.waitsAtTheFirst ?? waits
        }
        occupant.stop()
        return true
    }

    /// Frees the port when no restart did.
    func release() {
        occupant.stop()
    }
}

/// What the restarts of a client leaving from a `TakenSourcePort` saw.
private struct SeenRestarts {
    /// The error of each restart, in order.
    var errors: [NWError] = []
    /// The pending waits naming the client's server at the first restart.
    var waitsAtTheFirst: [String]?
}

/// The restart hook of a raw client whose server nothing listens for. A restart after the source address pair was in
/// use goes on, as `WaitingConnect` asks of a connect the kernel could not place; any other restart is recorded and
/// ends the client, so a client that restarted its refused connect fails the test instead of repeating for good.
final class RefusedConnectRestarts: Sendable {
    /// The errors of the restarts after an error other than `EADDRINUSE`.
    private let others = Mutex<[NWError]>([])

    /// The errors of the restarts asked for after an error other than `EADDRINUSE`, in order.
    var afterAnotherError: [NWError] {
        others.withLock { $0 }
    }

    /// The client's restart hook.
    func restarting(_ error: NWError) -> Bool {
        if case .posix(.EADDRINUSE) = error {
            return true
        }
        others.withLock { $0.append(error) }
        return false
    }
}
