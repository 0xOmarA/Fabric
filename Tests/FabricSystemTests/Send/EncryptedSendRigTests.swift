import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// Encrypted sends of a production app host whose prerequisites follow the room's membership (DC 9.3 to 9.5, 12.4;
/// C17, C35, C85), on a `HostRig`: the server is the rig's `MemoryHomeserver` with its stateful routes, the members
/// who are not the subject are `InProcessPeer`s, and the member whose decryption is the subject is an `InteropDevice`,
/// whose decryptions are matrix-nio's. Alice's host settles after every stimulus, so each test reads the host's final
/// word with no wall-clock wait.
@Suite(.scratchDirectory)
struct EncryptedSendRigTests {
    /// C35: the first message into a new direct chat is submitted as soon as the chat's creation settled (sync placed
    /// Alice's join): it goes out as one `m.room.encrypted` event whose key reached the invitee's device before the
    /// invitee joined, so nio, as that device, opens it; and `m.direct` lists the chat under the invitee (DC 9.5).
    @Test func firstMessageOfANewDirectChatDecryptsForTheInvitedInteropPeer() async throws {
        try await SendRig.with(named: "direct-first") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            try await rig.submit(raw: OpenDMCommand(user: bobAccount.userId))
            try await rig.settle()
            try await bob.receive(on: rig)
            let room = try RoomId(try #require(await bob.invites.first))

            // Act
            try await rig.send("first words", in: room)
            try await rig.settle()
            let opened = try await bob.open(room, on: rig)
            let puts = rig.puts(in: room)
            let direct = try await rig.call(
                .get, "user/\(RigPath.segment(rig.alice.user.userId.rawValue))/account_data/m.direct", body: nil, as: rig.alice.user)
            await bob.stop()

            // Assert
            #expect(puts.map(\.type) == ["m.room.encrypted"])
            #expect(opened.map(\.decrypted) == [true])
            #expect(opened.map(\.body) == ["first words"])
            #expect(direct == .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bobAccount.userId.rawValue), value: [.string(room.rawValue)])])))
        }
    }

    /// C85: Alice creates an encrypted room inviting Bob, Bob joins, and she sends; then she kicks Bob, invites him
    /// again (the invite first shares the room's history, whose bundle upload the server answers) and he rejoins, all
    /// through her host's membership intents, and she sends again. The member list her host
    /// holds is then complete with both members joined, as the server holds them, no membership change is left
    /// waiting, the second message is in a new Megolm session (Bob's leave retired the first), and nio, as Bob's only
    /// device, opens both messages.
    @Test func kickInviteAndRejoinKeepTheMemberListExactAndDecryptForTheInteropPeer() async throws {
        try await SendRig.with(named: "kick-rejoin") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let encryption = CreateRoomRequestInitialState(
                type: "m.room.encryption", stateKey: "", content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))
            try await rig.submit(raw: CreateRoomCommand(request: CreateRoomRequest(name: "Kick", invite: [bobAccount.userId], initialState: [encryption])))
            try await rig.settle()
            try await bob.receive(on: rig)
            let room = try RoomId(try #require(await bob.invites.first))
            let join = "rooms/\(RigPath.segment(room.rawValue))/join"
            try await rig.call(.post, join, as: bobAccount)
            try await rig.settle()
            try await rig.send("before the kick", in: room)
            try await rig.settle()
            rig.server.answerAlways(RequestPattern(.post, "/_matrix/media/v3/upload"), with: .response(.ok(["content_uri": "mxc://fabric.test/bundle"])))

            // Act
            try await rig.membership("kick", in: room, user: bobAccount.userId)
            try await rig.settle()
            let afterKick = rig.model.membership(of: bobAccount.userId, in: room)
            try await rig.membership("invite", in: room, user: bobAccount.userId)
            try await rig.settle()
            try await rig.call(.post, join, as: bobAccount)
            try await rig.settle()
            try await rig.send("after the rejoin", in: room)
            try await rig.settle()
            let members = try await rig.probe("room", room: room)
            let intents = try await rig.probe("intents")
            let sessions = rig.puts(in: room).compactMap(\.session)
            let opened = try await bob.open(room, on: rig)
            await bob.stop()

            // Assert
            #expect(afterKick == "leave")
            #expect(rig.model.membership(of: bobAccount.userId, in: room) == "join")
            #expect(try members.decode(Int.self, at: "joined") == 2)
            #expect(try members.decode(String.self, at: "coverage") == "2|2")
            #expect(try intents.member("intents").elements().filter { try $0.decode(String.self, at: "kind") == "sync.membership" }.isEmpty)
            #expect(sessions.count == 2)
            #expect(Set(sessions).count == 2)
            #expect(opened.map(\.session) == sessions)
            #expect(opened.map(\.body) == ["before the kick", "after the rejoin"])
            #expect(opened.map(\.decrypted) == [true, true])
        }
    }

    /// C17, R1-P10, leave-and-rejoin: while Alice's host has no network path (it sends no `/sync` meanwhile), Carol
    /// leaves, Bob invites her back, she rejoins and a new device of hers (the interop peer) appears, and more messages
    /// than one `/sync` timeline holds follow, Carol's first words after the rejoin among them, so the host's next
    /// `/sync` is limited. Once the path is back the host knows the room's members completely without any `GET
    /// /members`, opens Carol's words, and its next message goes out in a second Megolm session (Carol left, so the
    /// first was retired) whose key reached Carol's new device: nio, as that device, opens it.
    @Test func rejoinDuringGapDecryptsForTheInteropPeer() async throws {
        try await SendRig.with(named: "rejoin-gap") { rig in
            // Arrange
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            let carolAccount = try rig.model.registerUser("carol")
            let carol = try InProcessPeer(connection: rig.server, account: carolAccount)
            try await bob.uploadKeys(oneTimeKeys: 5)
            try await carol.uploadKeys(oneTimeKeys: 5)
            let room = try await bob.createRoom(inviting: [rig.alice.user.userId, carolAccount.userId], encrypted: true)
            _ = try await carol.sync()
            try await carol.join(room)
            try await rig.settle()
            try await rig.membership("join", in: room)
            try await rig.settle()
            try await rig.send("before the gap", in: room)
            try await rig.settle()
            _ = try await rig.app.command("path", [:])
            try await rig.settle()
            let syncsAtTheGap = rig.syncs
            try await rig.call(.post, "rooms/\(RigPath.segment(room.rawValue))/leave", as: carolAccount)
            _ = try await bob.sync()
            try await bob.invite(carolAccount.userId, to: room)
            let phone = try await InteropDevice(try rig.model.addDevice(for: carolAccount), on: rig)
            _ = try await carol.sync()
            try await carol.join(room)
            _ = try await bob.sync()
            for index in 0..<12 {
                _ = try await bob.send(text: "gap \(index)", in: room)
            }
            _ = try await carol.sync()
            let carolsWords = try await carol.send(text: "carol is back", in: room)

            let syncsDuringTheGap = rig.syncs - syncsAtTheGap

            // Act
            _ = try await rig.app.command("path", ["interface": "en0"])
            try await rig.settle()
            try await rig.send("after the rejoin", in: room)
            try await rig.settle()
            let members = try await rig.probe("room", room: room)
            let words = try await rig.probe("events", events: [carolsWords])
            let sessions = rig.puts(in: room).compactMap(\.session)
            let opened = try await phone.open(room, on: rig)
            await phone.stop()

            // Assert
            #expect(syncsDuringTheGap == 0)
            #expect(try members.decode(Int.self, at: "joined") == 3)
            #expect(try members.decode(String.self, at: "coverage") == "2|2")
            #expect(rig.requests(.get, under: "/_matrix/client/v3/rooms/", ending: "/members") == 0)
            #expect(try words.member("events").elements().map { try $0.decodeIfPresent(String.self, at: "body") } == ["carol is back"])
            #expect(sessions.count == 2)
            #expect(Set(sessions).count == 2)
            #expect(opened.filter { $0.session == sessions.last }.map(\.body) == ["after the rejoin"])
            #expect(opened.filter { $0.session == sessions.last }.map(\.decrypted) == [true])
        }
    }
}
