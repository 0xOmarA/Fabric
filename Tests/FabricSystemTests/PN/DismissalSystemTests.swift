import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Invites and dismissals at the presenter boundary (PN 1.7.3, 1.7.8; PN-S12a, PN-S21) on the in-process `HostRig`:
/// bob and the account's other device are in-process peers of the rig's server, and every read of the one shared
/// center or of the server's request log follows a settle.
@Suite(.scratchDirectory)
struct DismissalSystemTests {
    /// PN-S21: with only the agent running, an invite is posted once with the inviter's name and the room's name from
    /// the invite's stripped state, and no `/context` or `/event` request is made for it; an invite and the user's join
    /// that arrive in one gappy batch after a time the agent's `/sync`s were held post no invite.
    @Test func inviteNotifiesOnceFromStrippedStateWithoutFetch() async throws {
        try await HostRig.with(named: "s21-invite") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let flushRoom = try await catchUp.pairRooms(1)[0]
            let requestsBefore = rig.server.exchanges.count

            // Act
            try await catchUp.bobCreatesRoom(named: "Stripped Room S21")
            try await catchUp.settlePresented()
            let fetches = RigRequests.eventFetches(in: Array(rig.server.exchanges.dropFirst(requestsBefore)))
            let invitesBefore = try rig.center.adds(of: .invite)
            let night = try await RigNight.begin(catchUp, flush: flushRoom, rest: .awake)
            let gappy = try await catchUp.bobCreatesRoom(named: "Gappy Room S21")
            try await catchUp.otherDevice.join(gappy)
            _ = try await catchUp.bob.send(burst: 25, prefix: "gappy-s21", in: gappy)
            try await night.end(after: .seconds(5), rest: .awake)
            let joined = try await catchUp.owner.probe("room", account: catchUp.account.key, room: gappy)
            let invites = try rig.center.adds(of: .invite)

            // Assert
            #expect(invitesBefore.identifiers.count == 1)
            #expect(invitesBefore.first?.text.contains("Stripped Room S21") == true)
            #expect(invitesBefore.first?.text.contains("bob") == true)
            #expect(fetches.isEmpty)
            #expect(try joined.decode(Int64.self, at: "own") == OwnMembershipCode.joined)
            #expect(invites == invitesBefore)
        }
    }
}

extension CatchUpRig {
    /// Bob creates a private room named `name` inviting the account, as a client's `createRoom` with a name does, and
    /// syncs so his peer holds the room; returns it.
    @discardableResult
    func bobCreatesRoom(named name: String) async throws -> RoomId {
        let answer = try await RigClient(server: rig.server, account: bobAccount).call(
            .post, "createRoom", body: ["preset": "private_chat", "name": .string(name), "invite": [.string(account.user.userId.rawValue)]])
        guard let id = answer?.field("room_id")?.textValue else {
            throw RigCatchUpFailure.refused("createRoom")
        }
        try await bob.sync()
        return try RoomId(id)
    }
}

/// Readings of the requests members made.
enum RigRequests {
    /// The requests of `exchanges` that fetch one event or its context (`/event/`, `/context/`).
    static func eventFetches(in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for exchange in exchanges where exchange.request.path.contains("/context/") || exchange.request.path.contains("/event/") {
            found.append(exchange.request.path)
        }
        return found
    }
}
