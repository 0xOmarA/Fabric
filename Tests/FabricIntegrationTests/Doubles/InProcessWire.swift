import FabricAPI
import FabricCore
import FabricNet
import FabricTestDoubles
import FabricTestServer
import FabricTestTime

/// FabricNet's real coordinator, with its request building, deadlines and `FailureClassifier`, over one in-process
/// `MemoryHomeserver` at `https://example.org` (`MemoryTransport`, docs/TESTING.md 2, "Servers"), for one account whose
/// token never changes. The production composition of a component that takes a `RequestSender`, for tests whose
/// subject is how Fabric reads an answer rather than what a real server answers.
struct InProcessWire: Sendable {
    /// The server.
    let server: MemoryHomeserver
    /// The clocks of the coordinator and the server, which only the test moves.
    let time: ManualTimeSource
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The account.
    let account: AccountKey

    /// A fresh server, clock and coordinator.
    static func make(account: AccountKey) throws -> InProcessWire {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: "https://example.org")),
                credentials: StaticToken(token: AccessToken("in-process-token")), transport: MemoryTransport(servers: ["example.org": server]),
                time: time.timeSource, spill: .memoryOnly))
        return InProcessWire(server: server, time: time, coordinator: coordinator, account: account)
    }

    /// The account's scope.
    var scope: RequestScope { .account(account) }

    /// Makes the server answer every request of `pattern` with the Matrix error `errcode` and HTTP `status`.
    func answerAlways(_ pattern: RequestPattern, status: Int, errcode: String) {
        server.answerAlways(pattern, with: .response(.matrixError(status: status, errcode: errcode, message: "answered by the test")))
    }
}
