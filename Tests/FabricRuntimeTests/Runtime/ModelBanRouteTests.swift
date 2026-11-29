import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Testing

/// The test server's model answers `POST /rooms/{roomId}/ban` and `/unban` as it answers a kick (N28L-29: a ban had no
/// route, so it parked for scripts no test wrote and the design scene that sent it hung until the watchdog). A request
/// that parks is cancelled and fails the test by name, so a missing route can never hang it.
@Suite
struct ModelBanRouteTests {
    /// What went wrong with one request.
    enum Failure: Error {
        /// The request never reached the server.
        case neverArrived(String)
        /// No route answered it: it parked.
        case parked(String)
        /// The server did not answer it.
        case unanswered(String, ServerReply)
    }

    /// Noor bans Sam, who joined, with a reason; Sam's membership is `ban`. Noor unbans Sam; it is `leave`. A second unban
    /// of Sam, now not banned, is refused with 403, and so is a ban by Sam, who is not joined.
    @Test func banAndUnbanAnswerAndWriteTheMembership() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server)
        let noorAccount = try model.registerUser("noor")
        let samAccount = try model.registerUser("sam")
        let noor = try InProcessPeer(connection: server, account: noorAccount)
        let sam = try InProcessPeer(connection: server, account: samAccount)
        let room = try await noor.createRoom(inviting: [samAccount.userId], encrypted: false)
        try await sam.join(room)
        let target: JSONValue = ["user_id": .string(samAccount.userId.rawValue), "reason": "spam"]
        let noorTarget: JSONValue = ["user_id": .string(noorAccount.userId.rawValue)]

        // Act
        let ban = try await Self.post("ban", in: room, target, as: noorAccount, on: server)
        let banned = model.membership(of: samAccount.userId, in: room)
        let unban = try await Self.post("unban", in: room, target, as: noorAccount, on: server)
        let unbanned = model.membership(of: samAccount.userId, in: room)
        let unbanAgain = try await Self.post("unban", in: room, target, as: noorAccount, on: server)
        let banBySam = try await Self.post("ban", in: room, noorTarget, as: samAccount, on: server)

        // Assert
        #expect(ban == 200)
        #expect(banned == "ban")
        #expect(unban == 200)
        #expect(unbanned == "leave")
        #expect(unbanAgain == 403)
        #expect(banBySam == 403)
        #expect(model.membership(of: noorAccount.userId, in: room) == "join")
    }

    /// Posts `body` to `/rooms/{room}/{action}` as `account` and returns the status; a request that parks is cancelled and
    /// thrown as `.parked`.
    static func post(_ action: String, in room: RoomId, _ body: JSONValue, as account: ModelAccount, on server: MemoryHomeserver)
        async throws -> Int
    {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/\(action)"
        let before = server.exchanges.count
        let request = ServerRequest(.post, path, body: .bytes(body.encoded()), caller: .bearer(account.accessToken))
        let call = Task { await server.exchange(request) }
        var turns = 0
        while server.exchanges.count == before {
            turns += 1
            guard turns < 100_000 else {
                call.cancel()
                throw Failure.neverArrived(path)
            }
            await Task.yield()
        }
        let arrived = server.exchanges[before].id
        if server.parked.contains(where: { $0.id == arrived }) {
            call.cancel()
            throw Failure.parked(path)
        }
        let reply = await call.value
        guard case .answered(let answer) = reply else {
            throw Failure.unanswered(path, reply)
        }
        return answer.status
    }
}
