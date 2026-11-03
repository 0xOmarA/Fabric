import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricSync
import FabricTestHarness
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

    /// C50: while the server holds Alice's `/sync`s back, she creates an encrypted direct chat with Bob and sends into it
    /// at once, and joins an encrypted room Bob invited her to and sends into it at once. The message into the new chat
    /// waits with no request, because no sync has shown her join (the creation applies nothing locally); the message
    /// after the join reads the room's `m.room.encryption` and member list, which the invite's stripped state never
    /// gives, once each, and goes out. Once her `/sync`s are answered again the message into the new chat goes out too.
    /// Both are `m.room.encrypted`, never in clear, and nio, as Bob's only device, opens each.
    @Test func messagesSentWhileSyncIsHeldWaitForTheJoinAndDecryptForTheInteropPeer() async throws {
        try await SendRig.with(named: "held-sync") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let encryption: JSONValue = ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]
            let created = try await rig.call(
                .post, "createRoom", body: ["invite": [.string(rig.alice.user.userId.rawValue)], "initial_state": [encryption]], as: bobAccount)
            let joined = try RoomId(try #require(created.field("room_id")?.textValue))
            try await rig.settle()
            let joinedPath = "/_matrix/client/v3/rooms/\(RigPath.segment(joined.rawValue))/"
            rig.model.holdSyncs(of: rig.alice.user)

            // Act
            try await rig.submit(raw: OpenDMCommand(user: bobAccount.userId))
            try await rig.settle()
            try await bob.receive(on: rig)
            let direct = try RoomId(try #require(await bob.invites.first))
            try await rig.send("sent at once after the creation", in: direct)
            try await rig.membership("join", in: joined)
            try await rig.send("sent at once after the join", in: joined)
            try await rig.settle()
            let directWhileHeld = rig.puts(in: direct).map(\.type)
            let joinedWhileHeld = rig.puts(in: joined).map(\.type)
            let encryptionReads = rig.requests(.get, under: joinedPath, ending: "/state/m.room.encryption/")
            let memberReads = rig.requests(.get, under: joinedPath, ending: "/members")
            rig.model.releaseSyncs(of: rig.alice.user)
            try await rig.settle()
            let directAfterRelease = rig.puts(in: direct).map(\.type)
            try await rig.call(.post, "rooms/\(RigPath.segment(direct.rawValue))/join", as: bobAccount)
            let openedDirect = try await bob.open(direct, on: rig)
            let openedJoined = try await bob.open(joined, on: rig)
            await bob.stop()

            // Assert
            #expect(directWhileHeld.isEmpty)
            #expect(joinedWhileHeld == ["m.room.encrypted"])
            #expect(encryptionReads == 1)
            #expect(memberReads == 1)
            #expect(directAfterRelease == ["m.room.encrypted"])
            #expect(openedDirect.map(\.body) == ["sent at once after the creation"])
            #expect(openedJoined.map(\.body) == ["sent at once after the join"])
            #expect((openedDirect + openedJoined).map(\.decrypted) == [true, true])
        }
    }

    /// EI 1.18, 1.24: verifying Bob, with whom Alice shares no direct chat, creates one (`sync.openDM`) and sends the
    /// request into it only once her join is in room state, encrypted for Bob's device: nio, as that device, opens the one
    /// event as an `m.key.verification.request` to Bob from Alice's device offering SAS and QR codes. Alice's flow is
    /// recorded under that event's ID, and Bob's `m.key.verification.ready` relating to it (shaped by the spec's text: nio
    /// has no in-room verification of its own) moves the flow to `ready`, with Alice the initiator and Bob's device fixed
    /// as its peer.
    @Test func verifyingAUserWithoutAChatCreatesItSendsTheEncryptedRequestAndFollowsTheirReady() async throws {
        try await SendRig.with(named: "verify-user") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)

            // Act
            try await rig.submit(raw: VerificationCommand.start(.user(bobAccount.userId)))
            try await rig.settle()
            try await bob.receive(on: rig)
            let room = try RoomId(try #require(await bob.invites.first))
            try await rig.call(.post, "rooms/\(RigPath.segment(room.rawValue))/join", as: bobAccount)
            try await rig.settle()
            let opened = try await bob.open(room, on: rig)
            let requested = try await rig.probe("verificationFlows").member("flows").elements().map(FlowLine.init(json:))
            let request = try #require(opened.first)
            let ready: JSONValue = [
                "from_device": .string(bobAccount.deviceId.rawValue), "methods": ["m.sas.v1"],
                "m.relates_to": ["rel_type": "m.reference", "event_id": .string(request.eventId)],
            ]
            try await rig.call(.put, "rooms/\(RigPath.segment(room.rawValue))/send/m.key.verification.ready/ready1", body: ready, as: bobAccount)
            try await rig.settle()
            let answered = try await rig.probe("verificationFlows").member("flows").elements().map(FlowLine.init(json:))
            let puts = rig.puts(in: room)
            await bob.stop()

            // Assert
            #expect(puts.map(\.type) == ["m.room.encrypted"])
            #expect(opened.map(\.decrypted) == [true])
            #expect(request.content?.field("msgtype")?.textValue == "m.key.verification.request")
            #expect(request.content?.field("to")?.textValue == bobAccount.userId.rawValue)
            #expect(request.content?.field("from_device")?.textValue == rig.alice.user.deviceId.rawValue)
            #expect(request.content?.field("methods") == ["m.sas.v1", "m.qr_code.show.v1", "m.qr_code.scan.v1", "m.reciprocate.v1"])
            #expect(requested == [FlowLine(flow: request.eventId, peer: bobAccount.userId.rawValue, peerDevice: nil, role: "initiator", phase: "requested")])
            #expect(
                answered == [
                    FlowLine(flow: request.eventId, peer: bobAccount.userId.rawValue, peerDevice: bobAccount.deviceId.rawValue, role: "initiator", phase: "ready")
                ])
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

    /// C17, R1-P10, DC 6.7 and 6.10's first row: while the server holds Alice's `/sync`s back, Carol joins an encrypted
    /// room of Bob's and Alice's and more messages than one `/sync` timeline holds follow, none of them Carol's, so the
    /// next `/sync` is limited and its summary counts three joined members. A server that gives every member event
    /// (`asIs`) puts Carol's join in that sync's state: the member list stays complete and the next send needs no `GET
    /// /members`. A lazy-loading server (`lazyEverywhere`, `ResponseShaping.lazyMembers`) gives only the senders' member
    /// events, so the counts exceed the list Alice holds, the list reads partial, and exactly one `GET /members` comes
    /// before the send. Either way the send's key reaches Carol's device: nio, as that device, opens it (Alice's message
    /// from before Carol joined is no concern here).
    @Test(.tags(.serverQuirks), arguments: [ServerFace.asIs, .lazyEverywhere])
    func memberWhoJoinedInAGapGetsTheKeyWhetherOrNotTheServerLazyLoadsMembers(_ face: ServerFace) async throws {
        try await SendRig.with(named: "gap-joiner-\(face)") { rig in
            // Arrange
            if face == .lazyEverywhere {
                rig.server.shape(RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(rig.alice.user.accessToken))), .lazyMembers)
            }
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            let carolAccount = try rig.model.registerUser("carol")
            let carol = try await InteropDevice(carolAccount, on: rig)
            try await bob.uploadKeys(oneTimeKeys: 5)
            let room = try await bob.createRoom(inviting: [rig.alice.user.userId], encrypted: true)
            try await rig.settle()
            try await rig.membership("join", in: room)
            try await rig.settle()
            try await rig.send("before the gap", in: room)
            try await rig.settle()
            let membersPath = "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/members"
            let readsBeforeTheGap = rig.requests(.get, under: membersPath, ending: "/members")
            rig.model.holdSyncs(of: rig.alice.user)
            _ = try await bob.sync()
            try await bob.invite(carolAccount.userId, to: room)
            try await rig.call(.post, "rooms/\(RigPath.segment(room.rawValue))/join", as: carolAccount)
            _ = try await bob.sync()
            for index in 0..<12 {
                _ = try await bob.send(text: "gap \(index)", in: room)
            }

            // Act
            rig.model.releaseSyncs(of: rig.alice.user)
            try await rig.settle()
            try await rig.send("after the gap", in: room)
            try await rig.settle()
            let afterTheGap = Array(
                rig.server.exchanges.filter { $0.request.caller == .bearer(rig.alice.user.accessToken) }.map(\.request).drop { request in
                    !(request.method == .get && request.path == membersPath) && !request.path.contains("/send/m.room.encrypted/")
                }.prefix(2))
            let reads = rig.requests(.get, under: membersPath, ending: "/members") - readsBeforeTheGap
            let members = try await rig.probe("room", room: room)
            let sessions = rig.puts(in: room).compactMap(\.session)
            let lastOpened = try await carol.open(room, on: rig).last { $0.session == sessions.last }
            await carol.stop()

            // Assert
            #expect(reads == (face == .lazyEverywhere ? 1 : 0))
            #expect(afterTheGap.first.map { $0.method == .get && $0.path == membersPath } == (face == .lazyEverywhere))
            #expect(try members.decode(Int.self, at: "joined") == 3)
            #expect(lastOpened?.body == "after the gap")
            #expect(lastOpened?.decrypted == true)
        }
    }
}

/// One flow of the host's `verificationFlows` probe, as the verification test compares it.
struct FlowLine: Sendable, Equatable {
    /// The flow's ID: the request's event ID for an in-room flow.
    let flow: String
    /// The peer user.
    let peer: String
    /// The peer's device, once the flow fixed it.
    let peerDevice: String?
    /// `initiator` or `responder`.
    let role: String
    /// The phase's case name.
    let phase: String

    /// A line from its parts.
    init(flow: String, peer: String, peerDevice: String?, role: String, phase: String) {
        self.flow = flow
        self.peer = peer
        self.peerDevice = peerDevice
        self.role = role
        self.phase = phase
    }

    /// Decodes `flow`, `peer`, `peerDevice` (null while the flow has fixed none), `role` and `phase`.
    init(json: JSONView) throws {
        flow = try json.decode(String.self, at: "flow")
        peer = try json.decode(String.self, at: "peer")
        let device = json["peerDevice"]
        peerDevice = device?.isNull == false ? try device?.value().textValue : nil
        role = try json.decode(String.self, at: "role")
        phase = try json.decode(String.self, at: "phase")
    }
}
