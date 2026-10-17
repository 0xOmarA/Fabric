import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The `/sync` requests the backbone system tests match at the fault proxy.
enum SystemSync {
    /// The path of `/sync`.
    static let path = "/_matrix/client/v3/sync"

    /// The proxy match of every `/sync`.
    static let any = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: path) + "$")

    /// The proxy match of a `/sync` continuation (it carries `since`).
    static let continuation = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: path) + "$", since: .present)

    /// The proxy match of a long poll (a continuation asking the server to wait 30 s).
    static let longPoll = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: path) + "$", since: .present, query: ["timeout": "30000"])
}

extension SystemScenario {
    /// A room created by `creator` at the server, with `account` invited and `count` state events of `size` bytes each
    /// (about `count × size` bytes of state in the response that joins it); `account` is not joined.
    func heavyRoom(by creator: TestAccount, inviting account: SystemAccount, count: Int, size: Int) async throws -> RoomId {
        let room = try await createRoom(named: "heavy", by: creator, inviting: account.user)
        try await fillState(of: room, by: creator, count: count, size: size)
        return room
    }

    /// The `/sync` entries of the proxy log from position `mark`.
    func syncLog(since mark: Int) async throws -> [ProxyLogEntry] {
        try await proxy.log(since: mark).filter { $0.path == SystemSync.path }
    }

    /// The index of the proxy's next logged request: a mark for later reads (`FaultProxy.logMark()`).
    func logMark() async throws -> Int {
        try await proxy.logMark()
    }
}
