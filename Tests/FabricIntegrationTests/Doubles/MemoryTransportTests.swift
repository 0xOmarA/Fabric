import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `MemoryTransport`: FabricNet's real coordinator over `MemoryHomeserver`, so runtime and app compositions run against
/// an in-process server (docs/TESTING.md 2, "Servers").
@Suite(.scratchDirectory)
struct MemoryTransportTests {
    /// A coordinator request reaches the server of its host with the account's bearer token and its path, and the
    /// answer decodes with the server clock's `Date`, read back by FabricNet from the header text.
    @Test func coordinatorRequestReachesItsServerWithItsTokenAndDecodesTheDatedAnswer() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let fixture = try Self.coordinator(over: server)
        server.enqueue(.response(.ok(["versions": ["v1.11"]])), for: Self.versions)

        // Act
        let received = try await fixture.coordinator.read(
            GetVersions(), scope: fixture.scope, options: ReadOptions(base: SendOptions(trace: .random())))

        // Assert
        let exchange = try #require(server.exchanges.first)
        #expect(received.value.versions == ["v1.11"])
        #expect(received.serverDate == .known(MemoryHomeserver.defaultEpoch))
        #expect(exchange.request.path == "/_matrix/client/versions")
        #expect(exchange.request.caller == .bearer(AccessToken("token-1")))
        #expect(exchange.disposition == .answered(status: 200, by: .queued))
    }

    /// A request the server holds stays on the wire until answered; cancelling its caller withdraws it from the server.
    @Test func cancelledCoordinatorRequestIsWithdrawnFromTheServer() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let fixture = try Self.coordinator(over: server)
        let client = Activity.untracked.root("client") {
            await netOutcome { () async throws(NetworkFailure) in
                try await fixture.coordinator.send(Logout(), scope: fixture.scope, options: SendOptions(trace: .random()))
            }
        }
        _ = await server.awaitRequest(Self.logout)
        let parkedBefore = server.parked.count

        // Act
        client.cancel()
        let outcome = await client.value

        // Assert
        #expect(parkedBefore == 1)
        #expect(server.exchanges.map(\.disposition) == [.withdrawn])
        #expect(server.parked.isEmpty)
        #expect((try? outcome.get()) == nil)
    }

    /// Connection faults reach the coordinator as transport failures that FabricNet classifies: a lost read is lost
    /// connectivity, a lost write an unknown outcome, a write that timed out after leaving an unknown outcome too.
    @Test func faultsReachTheCoordinatorAsTransportFailures() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let fixture = try Self.coordinator(over: server)
        server.enqueue(.fault(.connectionLost), for: Self.versions)
        server.enqueue(.fault(.connectionLost), for: Self.logout)
        server.enqueue(.fault(.timedOut), for: Self.logout)
        let options = SendOptions(trace: .random())

        // Act
        let lostRead = await netOutcome { () async throws(NetworkFailure) in
            try await fixture.coordinator.send(GetVersions(), scope: fixture.scope, options: options)
        }
        let lostWrite = await netOutcome { () async throws(NetworkFailure) in
            try await fixture.coordinator.send(Logout(), scope: fixture.scope, options: options)
        }
        let timedOutWrite = await netOutcome { () async throws(NetworkFailure) in
            try await fixture.coordinator.send(Logout(), scope: fixture.scope, options: options)
        }

        // Assert
        #expect(lostRead.networkFailure == .connectivity(.lostAfterSend))
        #expect(lostWrite.networkFailure == .outcomeUnknown(.connectionLostAfterSend))
        #expect(timedOutWrite.networkFailure == .outcomeUnknown(.timedOutAfterSend))
    }

    /// The adapter reports each kind of reply as URL loading would: an answer as head, bytes and response; a server
    /// that cannot be reached as not connected before the request left; a host with no server as a name that does not
    /// resolve, which no server logs.
    @Test func repliesAreReportedAsURLLoadingReportsThem() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let transport = MemoryTransport(servers: ["example.org": server])
        server.enqueue(.response(.ok(["versions": []])), for: Self.versions)
        server.enqueue(.fault(.notConnected), for: Self.versions)
        let answered = RecordingObserver()
        let unreachable = RecordingObserver()
        let unknownHost = RecordingObserver()

        // Act
        _ = transport.start(try Self.request("https://example.org/_matrix/client/versions"), observer: answered)
        _ = transport.start(try Self.request("https://example.org/_matrix/client/versions"), observer: unreachable)
        _ = transport.start(try Self.request("https://elsewhere.test/_matrix/client/versions"), observer: unknownHost)

        // Assert
        #expect(answered.events == ["head", "received 15", "response 200 memory 15"])
        #expect(unreachable.events == ["failed notConnectedToInternet notStarted"])
        #expect(unknownHost.events == ["failed cannotFindHost notStarted"])
        #expect(server.exchanges.count == 2)
    }

    /// A download's 2xx body is written to the file its plan names and the head is recorded; an error body of a
    /// download stays in memory and writes no file.
    @Test func downloadBodyIsWrittenToThePlansFileAndAnErrorBodyIsNot() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let transport = MemoryTransport(servers: ["example.org": server])
        let folder = try TestScratch.newFolder(named: "downloads")
        let media = RequestPattern(.get, pathPrefix: "/_matrix/client/v1/media/download/")
        server.enqueue(.response(ServerResponse(status: 200, body: .bytes([1, 2, 3], contentType: "image/png"))), for: media)
        server.enqueue(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "gone")), for: media)
        let saved = Self.plan(folder.appending(path: "saved"))
        let missing = Self.plan(folder.appending(path: "missing"))
        let first = RecordingObserver()
        let second = RecordingObserver()

        // Act
        _ = transport.start(try Self.request(Self.mediaURL, destination: .file(saved)), observer: first)
        _ = transport.start(try Self.request(Self.mediaURL, destination: .file(missing)), observer: second)

        // Assert
        #expect(first.events == ["head", "received 3", "response 200 file 3"])
        #expect(try Data(contentsOf: saved.url) == Data([1, 2, 3]))
        #expect(saved.head.head?.status == 200)
        #expect(second.events.last == "response 404 memory 40")
        #expect(!FileManager.default.fileExists(atPath: missing.url.path(percentEncoded: false)))
        #expect(missing.head.head?.status == 404)
    }

    /// The wire counts each request its server holds from the moment the server receives it to the moment the server
    /// hands its reply back (CR-W13-168): a parked request counts until it is answered or withdrawn, while one answered
    /// on arrival and one for a host with no server never count.
    @Test func heldByServersCountsEachRequestFromItsArrivalUntilItsReply() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let transport = MemoryTransport(servers: ["example.org": server])
        let held = RequestPattern(.get, "/_matrix/client/v3/held")
        server.enqueue(.response(.ok(["versions": []])), for: Self.versions)

        // Act
        _ = transport.start(try Self.request("https://example.org/_matrix/client/versions"), observer: RecordingObserver())
        _ = transport.start(try Self.request("https://elsewhere.test/_matrix/client/versions"), observer: RecordingObserver())
        let afterAnswersOnArrival = transport.heldByServers
        _ = transport.start(try Self.request("https://example.org/_matrix/client/v3/held"), observer: RecordingObserver())
        let withdrawn = transport.start(try Self.request("https://example.org/_matrix/client/v3/held"), observer: RecordingObserver())
        let whileParked = transport.heldByServers
        server.answer(held, with: .ok([:]))
        let afterTheAnswer = transport.heldByServers
        withdrawn.cancel()
        let afterTheWithdrawal = transport.heldByServers

        // Assert
        #expect(afterAnswersOnArrival == 0)
        #expect(whileParked == 2)
        #expect(afterTheAnswer == 1)
        #expect(afterTheWithdrawal == 0)
        #expect(server.parked.isEmpty)
    }

    /// The wire lets a request go only once FabricNet's observer heard its reply (CR-W13-168), so FabricNet's count of
    /// an exchange on the wire never falls after the wire's: while the observer hears a parked request's answer, and
    /// while it hears a withdrawal, the wire still counts that request as held, and once the observer returned it does
    /// not. A member's own rest in a rig, which other tasks may answer into, relies on that order.
    @Test func heldByServersLetsARequestGoOnlyOnceTheObserverHeardItsReply() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let transport = MemoryTransport(servers: ["example.org": server])
        let held = RequestPattern(.get, "/_matrix/client/v3/held")
        let answered = HeldCountObserver(reading: transport)
        let withdrawn = HeldCountObserver(reading: transport)
        _ = transport.start(try Self.request("https://example.org/_matrix/client/v3/held"), observer: answered)
        let handle = transport.start(try Self.request("https://example.org/_matrix/client/v3/held"), observer: withdrawn)

        // Act
        server.answer(held, with: .ok([:]))
        let afterTheAnswer = transport.heldByServers
        handle.cancel()
        let afterTheWithdrawal = transport.heldByServers

        // Assert
        #expect(answered.heldWhileFinishing == [2])
        #expect(withdrawn.heldWhileFinishing == [1])
        #expect(afterTheAnswer == 1)
        #expect(afterTheWithdrawal == 0)
    }

    // MARK: Support

    /// The versions requests.
    private static let versions = RequestPattern(.get, "/_matrix/client/versions")
    /// The logout requests.
    private static let logout = RequestPattern(.post, "/_matrix/client/v3/logout")
    /// A media download URL.
    private static let mediaURL = "https://example.org/_matrix/client/v1/media/download/example.org/abc"

    /// A coordinator on its own clock over `server` at `https://example.org`, for one account whose token is `token-1`.
    private static func coordinator(over server: MemoryHomeserver) throws -> CoordinatorOverServer {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: "https://example.org")),
                credentials: StaticToken(token: AccessToken("token-1")),
                transport: MemoryTransport(servers: ["example.org": server]), time: ManualTimeSource().timeSource,
                spill: .memoryOnly))
        return CoordinatorOverServer(coordinator: coordinator, scope: .account(account))
    }

    /// A GET of `url` with no credential, its body to `destination`.
    private static func request(_ url: String, destination: BodyDestination = .memory) throws -> TransportRequest {
        TransportRequest(
            method: .get, url: try #require(URL(string: url)), headers: [], authorization: .none, body: .none,
            session: .api, backstop: .after(.seconds(30)), destination: destination)
    }

    /// A whole-body download plan writing to `url`.
    private static func plan(_ url: URL) -> FileBodyPlan {
        FileBodyPlan(url: url, start: .wholeBody, head: ResponseHeadRecord())
    }
}

/// A coordinator and the scope of its one account.
private struct CoordinatorOverServer {
    /// The coordinator.
    let coordinator: RequestCoordinator
    /// The account's scope.
    let scope: RequestScope
}

/// Records what a transport reports, as short lines.
private final class RecordingObserver: TransportObserver {
    /// The lines in order.
    private let lines = Mutex<[String]>([])

    /// The lines so far.
    var events: [String] {
        lines.withLock { $0 }
    }

    /// The head arrived.
    func transportReceivedHead() {
        lines.withLock { $0.append("head") }
    }

    /// Body bytes arrived.
    func transportReceived(byteCount: Int) {
        lines.withLock { $0.append("received \(byteCount)") }
    }

    /// Request bytes went out.
    func transportSent(totalBytes: Int64) {
        lines.withLock { $0.append("sent \(totalBytes)") }
    }

    /// The exchange ended.
    func transportFinished(_ completion: TransportCompletion) {
        let line: String
        switch completion {
        case .response(let response):
            switch response.body {
            case .memory(let bytes): line = "response \(response.status) memory \(bytes.count)"
            case .source(let source): line = "response \(response.status) file \(source.byteCount)"
            }
        case .failed(let code, let start):
            line = "failed \(code) \(start)"
        case .cancelled(let start):
            line = "cancelled \(start)"
        }
        lines.withLock { $0.append(line) }
    }
}

/// Reads its wire's held count at each completion it hears, as FabricNet's exchange would read the world at that moment.
private final class HeldCountObserver: TransportObserver {
    /// The wire whose count it reads.
    private let transport: MemoryTransport
    /// The counts read, one per completion.
    private let readings = Mutex<[Int]>([])

    /// An observer reading `transport`'s held count.
    init(reading transport: MemoryTransport) {
        self.transport = transport
    }

    /// The wire's held count at each completion, in order.
    var heldWhileFinishing: [Int] {
        readings.withLock { $0 }
    }

    /// The head arrived.
    func transportReceivedHead() {}

    /// Body bytes arrived.
    func transportReceived(byteCount: Int) {}

    /// Request bytes went out.
    func transportSent(totalBytes: Int64) {}

    /// The exchange ended: reads the count while the reply is being heard.
    func transportFinished(_ completion: TransportCompletion) {
        let held = transport.heldByServers
        readings.withLock { $0.append(held) }
    }
}
