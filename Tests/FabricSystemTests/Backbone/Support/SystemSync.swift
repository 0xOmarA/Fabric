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
        let created = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "heavy", "invite": [.string(account.user.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        let blob = String(repeating: "x", count: size)
        for index in 0..<count {
            _ = try await instance.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/org.fabric.test.heavy/\(index)", body: ["blob": .string(blob)]),
                as: creator
            ).requiring(status: 200..<300, path: "state")
        }
        return room
    }

    /// The `/sync` entries of the proxy log from position `mark`.
    func syncLog(since mark: Int) async throws -> [ProxyLogEntry] {
        try await proxy.log(since: mark).filter { $0.path == SystemSync.path }
    }

    /// The proxy log's length now: a mark for later reads.
    func logMark() async throws -> Int {
        try await proxy.log().count
    }
}
