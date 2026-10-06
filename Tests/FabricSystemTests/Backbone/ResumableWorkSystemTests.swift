import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Multi-step work that outlives an owner (backbone 2.1, 3.2 step 4; DC 6.5, 6.9; attacks R3-INTEGRITY-06,
/// R3-PERFORMANCE-03, R3-PERFORMANCE-07): acquisition empties `staging/spill/`, and the work that read a file there
/// fetches again instead of failing.
@Suite(.serialized, .scratchDirectory)
struct ResumableWorkSystemTests {
    /// `repairResumesAfterHandoverBetweenStateChunks`: the room's `/state` answer is replaced by its real state plus
    /// 20,000 synthetic members (synthetic: a weaker oracle for the server, exact for Fabric's chunking). The owning app
    /// repairs the room, applying the snapshot in chunks of at most 2,000 keys, and is killed once more than 4 chunks
    /// and fewer than all are in the store; the agent takes over, finds the snapshot's file gone with the acquisition,
    /// fetches `/state` again (now the real state plus 19,000 of those members) and completes: the room holds exactly
    /// the second snapshot's members (the 1,000 keys absent from it are deleted), it is healthy again, and no spill file
    /// of the repair is left.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func repairResumesAfterHandoverBetweenStateChunks() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("repair", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let app = try await scenario.launch(.app)
            let first = try await app.waitForOwning(account.key)
            let real = try await scenario.roomState(room, as: account.user)
            let realMembers = real.filter { (try? $0.decode(String.self, at: "type")) == "m.room.member" }.count
            let path = SyntheticState.match(room)
            try await scenario.proxy.addRule(path, .replace(SyntheticState.response(real, members: 0..<20_000, room: room), forward: .never), times: 1)
            try await eventually("the room is caught up", timeout: .seconds(60)) {
                try await app.probe("room", account: account.key, room: room).decode(Int64.self, at: "members") == Int64(realMembers)
            }

            // Act
            try await app.command(
                "submit", ["account": .string(account.key.rawValue), "raw": ["kind": "sync.repairRoom", "payloadVersion": 1, "payload": ["room": .string(room.rawValue)]]])
            try await eventually("the first snapshot starts applying", timeout: .seconds(120), interval: .milliseconds(10)) {
                try await app.probe("room", account: account.key, room: room).decode(Int64.self, at: "members") > Int64(realMembers)
            }
            try await scenario.proxy.addRule(path, .replace(SyntheticState.response(real, members: 0..<19_000, room: room), forward: .never), times: 1)
            let atKill = try await eventuallyFinds("more than four chunks are in the store", timeout: .seconds(120), interval: .milliseconds(5)) {
                let members = try await app.probe("room", account: account.key, room: room).decode(Int64.self, at: "members")
                return members > 8_000 ? members : nil
            }
            try await app.kill()
            try await agent.waitForOwning(account.key, after: first)
            let healed = try await eventuallyFinds("the repair completes", timeout: .seconds(300), interval: .milliseconds(200)) { () async throws -> Int64? in
                let state = try await agent.probe("room", account: account.key, room: room)
                guard state[JSONKey("health")]?.isNull == true else {
                    return nil
                }
                return try state.decode(Int64.self, at: "members")
            }
            let spill = RootFiles.entries(of: scenario.root.appending(path: "accounts/\(account.key.rawValue)/staging/spill", directoryHint: .isDirectory))
            let liveRepairs = try await agent.liveIntentKinds(of: account.key).filter { $0 == "sync.repairRoom" }

            // Assert
            #expect(atKill < Int64(realMembers + 20_000))
            #expect(healed == Int64(realMembers + 19_000))
            #expect(spill.filter { $0.hasPrefix("intent-") }.isEmpty)
            #expect(liveRepairs.isEmpty)
        }
    }

    /// `bootstrapChunkInterruptedByAcquisitionReRunsFromPending`: the agent signs a new device of a user in four rooms
    /// in (the agent never bootstraps); an app takes over and its bootstrap job's chunk request is swallowed at the
    /// server's door; the app is killed and the agent acquires, which empties the spill folder; the next app's job
    /// finds the chunk's rooms pending again and applies them: every plan row is done and every room has full state.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func bootstrapChunkInterruptedByAcquisitionReRunsFromPending() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let user = try await scenario.instance.registerUser(prefix: "bootstrap")
            var rooms: [RoomId] = []
            for index in 0..<4 {
                let room = try await scenario.createRoom(named: "bootstrap \(index)", by: creator, inviting: user)
                try await scenario.join(room, user: user)
                rooms.append(room)
            }
            let agent = try await scenario.launch(.agent)
            let account = try await agent.provision(user, homeserver: scenario.homeserver)
            let first = try await agent.waitForOwning(account.key)
            try await eventually("the skeleton is applied with a pending plan", timeout: .seconds(60), interval: .milliseconds(100)) {
                (try? await agent.probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states").count) ?? 0 >= rooms.count
            }
            try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .blackHole, times: 1)
            let interrupted = try await scenario.launch(.app)
            try await interrupted.waitForOwning(account.key)
            try await eventually("the bootstrap chunk is at the server", timeout: .seconds(60)) {
                try await scenario.proxy.pending().blackHoles >= 1
            }

            // Act
            try await interrupted.kill()
            let second = try await agent.waitForOwning(account.key, after: first)
            let resumed = try await scenario.launch(.app)
            try await resumed.waitForOwning(account.key, after: second)
            try await eventually("the bootstrap completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                let states = try await resumed.probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states")
                return !states.isEmpty && states.allSatisfy { $0 == 3 }
            }
            var coverages: [String] = []
            for room in rooms {
                coverages.append((try? await resumed.probe("room", account: account.key, room: room).decode(String.self, at: "coverage")) ?? "")
            }

            // Assert
            #expect(coverages.count == rooms.count)
            #expect(coverages.allSatisfy { $0.hasSuffix("|2") })
        }
    }
}

/// `/state` answers with synthetic members added to a room's real state.
private enum SyntheticState {
    /// The proxy match of `room`'s `/state`, with the room ID's sigil and colon in either their plain or their
    /// percent-encoded form (Fabric encodes the path segment).
    static func match(_ room: RoomId) -> ProxyMatch {
        let pattern = NSRegularExpression.escapedPattern(for: room.rawValue).replacingOccurrences(of: "!", with: "(!|%21)").replacingOccurrences(
            of: ":", with: "(:|%3A)")
        return ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/" + pattern + "/state$")
    }

    /// The answer: `real` followed by one joined member event per index of `members`.
    static func response(_ real: [JSONView], members: Range<Int>, room: RoomId) throws -> ReplacementResponse {
        var events = try real.map { try $0.value() }
        for index in members {
            let user = JSONValue.string("@synthetic-\(index):fabric.test")
            events.append([
                "type": "m.room.member", "state_key": user, "sender": user, "content": ["membership": "join"], "event_id": .string("$synthetic-\(index)"),
                "origin_server_ts": 1_700_000_000_000, "room_id": .string(room.rawValue),
            ])
        }
        return ReplacementResponse(status: 200, body: .json(.array(events)))
    }
}

extension SystemScenario {
    /// The state events of `room` as the server answers `/state` to `user`.
    func roomState(_ room: RoomId, as user: TestAccount) async throws -> [JSONView] {
        try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: user)
            .requiring(status: 200..<300, path: "state").document().root.elements()
    }

    /// A room `creator` creates at the server with `invitee` invited.
    func createRoom(named name: String, by creator: TestAccount, inviting invitee: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name), "invite": [.string(invitee.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        return try created.document().root.decode(RoomId.self, at: "room_id")
    }
}
