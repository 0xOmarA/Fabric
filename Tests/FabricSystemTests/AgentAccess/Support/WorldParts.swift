import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A part of the standard world beyond its base (agent access 17.3). The base (alice, bob and carol as tenant users,
/// the plain room, the separated room and the scratch rooms) is built for every scenario; a part is built only when a
/// scenario asks for it (`MCPScenario.with(world:)`, before the owner first syncs) or a case first names it (a role or a
/// probe that reads it), so a case pays only for what it uses. Each part is built once per scenario.
enum WorldPart: Sendable, Hashable, CaseIterable {
    /// bob and carol as matrix-nio peers, logged in on their registration devices, straight at tuwunel.
    case nioPeers
    /// An encrypted room nio's bob created, invited alice to and she joined.
    case encryptedRoom
    /// An encrypted direct chat nio's bob started with alice, as Fabric and most clients create them: `is_direct` on
    /// the invite and alice's `m.direct` naming it.
    case encryptedDirectChat
    /// Bob's 30 seeded messages in the plain room, and in the encrypted room when that is built (mentions, a reply, a
    /// thread, an edit, a reaction, an image and a long message among them).
    case seededHistory
    /// A room bob invited alice to, which she has not answered.
    case pendingInvitation
    /// A public room bob published in the directory under an alias, which alice has not joined.
    case publicRoom
    /// A room bob created whose join rule is `knock`, which alice has not joined.
    case knockOnlyRoom
    /// A room alice joined and left.
    case leftRoom
    /// A room alice shares with bob and has muted (a `room` push rule with no actions).
    case mutedRoom
    /// Public rooms in the directory beside the public room, none of which alice joined.
    case directoryEntries
    /// Marker texts in every untrusted position (`UntrustedMarkers`, AA-G17): nio's bob writes a message, a file's
    /// name, his display name, the plain room's name and topic and an invitation's reason, and publishes a room in the
    /// directory whose name, topic and alias are markers; alice's own display name and her scratch rooms' names hold
    /// markers too, as another of her clients or agents would set them.
    case untrustedMarkers
    /// A room bob created and alice joined whose messages together pass the result budget (`LongMessageRoom`, AA-G15).
    case longMessageRoom
}

/// The parts of one scenario's world built so far, the world's nio peers and its pool of fresh devices (agent access
/// 17.3). Every identifier and text a part made is recorded here, so oracles compare.
actor WorldParts {
    /// The rig the world lives on.
    let rig: ProcessRig
    /// The base world.
    let world: StandardWorld
    /// The nio peers started so far.
    private var peers: [WorldPerson: NioPeer] = [:]
    /// The fresh devices handed out so far, each once.
    private var devices: [FreshDevice] = []
    /// The parts built.
    private var built: Set<WorldPart> = []
    /// How many parts were built so far, which a caller compares to know whether a read built one.
    var builtCount: Int {
        built.count
    }
    /// The rooms the parts made.
    private var rooms: [WorldPart: RoomId] = [:]
    /// The public room's alias.
    private var alias: String?
    /// The directory entries' rooms and names.
    private var entries: [DirectoryEntry] = []
    /// Bob's seeded messages by room.
    private var seeded: [RoomId: [SeededMessage]] = [:]
    /// How many fresh names were given.
    private var names = 0
    /// The corpus files written so far.
    private var files: [WorldFile: URL] = [:]
    /// The markers planted, once `untrustedMarkers` is built.
    private var markers: UntrustedMarkers?

    /// The parts of `world` on `rig`, none built yet.
    init(rig: ProcessRig, world: StandardWorld) {
        self.rig = rig
        self.world = world
    }

    /// Builds `part` (and the parts it needs) unless it is built; `true` when this call built it, so the caller settles
    /// the rig to carry its news to the owner.
    @discardableResult
    func build(_ part: WorldPart) async throws -> Bool {
        guard !built.contains(part) else {
            return false
        }
        switch part {
        case .nioPeers:
            for person in [WorldPerson.bob, .carol] {
                _ = try await nio(person)
            }
        case .encryptedRoom:
            rooms[part] = try await encryptedRoom(direct: false)
        case .encryptedDirectChat:
            let room = try await encryptedRoom(direct: true)
            try await request(.put, "/_matrix/client/v3/user/\(world.alice.user.userID.rawValue)/account_data/m.direct",
                body: [JSONKey(world.bob.userID.rawValue): [.string(room.rawValue)]], as: world.alice.user)
            rooms[part] = room
        case .seededHistory:
            seeded[world.plainRoom] = try await seed(world.plainRoom)
            if let encrypted = rooms[.encryptedRoom] {
                seeded[encrypted] = try await seed(encrypted)
            }
        case .pendingInvitation:
            rooms[part] = try await createRoom(["name": .string(rig.tenant.name("Invitation")), "invite": [.string(world.alice.user.userID.rawValue)]])
        case .publicRoom:
            let localpart = rig.tenant.name("kit-public").lowercased()
            rooms[part] = try await createRoom([
                "name": .string(rig.tenant.name("Public room")), "preset": "public_chat", "visibility": "public", "room_alias_name": .string(localpart),
            ])
            alias = "#\(localpart):\(rig.tenant.serverName)"
        case .knockOnlyRoom:
            rooms[part] = try await createRoom([
                "name": .string(rig.tenant.name("Knock room")),
                "initial_state": [["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]]],
            ])
        case .leftRoom:
            let room = try await rig.room(createdBy: world.bob, joining: [world.alice.user])
            try await request(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:], as: world.alice.user)
            rooms[part] = room
        case .mutedRoom:
            let room = try await rig.room(createdBy: world.bob, joining: [world.alice.user])
            try await request(.put, "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)", body: ["actions": []], as: world.alice.user)
            rooms[part] = room
        case .directoryEntries:
            for number in 1...2 {
                let name = rig.tenant.name("Directory entry \(number)")
                let room = try await createRoom(["name": .string(name), "preset": "public_chat", "visibility": "public"])
                entries.append(DirectoryEntry(room: room, name: name))
            }
        case .untrustedMarkers:
            let planted = UntrustedMarkers.fresh()
            rooms[part] = try await plant(planted)
            markers = planted
        case .longMessageRoom:
            rooms[part] = try await LongMessageRoom.build(on: rig, bob: world.bob, alice: world.alice.user)
        }
        built.insert(part)
        return true
    }

    /// The room `part` made, building the part first when it is not built.
    func room(_ part: WorldPart) async throws -> RoomId {
        try await build(part)
        guard let room = rooms[part] else {
            throw WorldPartsFailure.partHasNoRoom(part)
        }
        return room
    }

    /// The public room's alias, building the room first when it is not built.
    func publicAlias() async throws -> String {
        try await build(.publicRoom)
        guard let alias else {
            throw WorldPartsFailure.partHasNoRoom(.publicRoom)
        }
        return alias
    }

    /// The directory entries, building them first when they are not built.
    func directoryEntries() async throws -> [DirectoryEntry] {
        try await build(.directoryEntries)
        return entries
    }

    /// The markers planted in the world's untrusted positions, planting them first when they are not.
    func untrustedMarkers() async throws -> UntrustedMarkers {
        try await build(.untrustedMarkers)
        guard let markers else {
            throw WorldPartsFailure.partHasNoRoom(.untrustedMarkers)
        }
        return markers
    }

    /// Bob's seeded messages in `room`, oldest first, empty when the history was not seeded there.
    func seededMessages(in room: RoomId) -> [SeededMessage] {
        seeded[room] ?? []
    }

    /// nio's `person`, logged in on the person's registration device straight at tuwunel, started on first use.
    func nio(_ person: WorldPerson) async throws -> NioPeer {
        if let peer = peers[person] {
            return peer
        }
        let account =
            switch person {
            case .bob: world.bob
            case .carol: world.carol
            }
        let peer = try await NioPeer.start(account: account, homeserver: rig.tenant.serverURL, extensions: Self.extensions)
        peers[person] = peer
        try await peer.syncOnce()
        return peer
    }

    /// A fresh second device of alice's from the pool (agent access 17.3's `.ownDevice(.fresh)`): a new password login
    /// of alice's at tuwunel, unverified and never handed out again, with nio logged in on it and its keys uploaded.
    func freshDevice() async throws -> FreshDevice {
        let response = try await rig.tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(world.alice.user.userID.rawValue)],
                    "password": .string(world.alice.user.password), "initial_device_display_name": .string("Kit device \(devices.count + 1)"),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        let account = TestAccount(
            userID: world.alice.user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"),
            accessToken: try root.decode(String.self, at: "access_token"), password: world.alice.user.password)
        let peer = try await NioPeer.start(account: account, homeserver: rig.tenant.serverURL, extensions: Self.extensions)
        let device = FreshDevice(account: account, peer: peer)
        devices.append(device)
        try await peer.syncOnce()
        return device
    }

    /// The fresh devices handed out so far, oldest first.
    var freshDevices: [FreshDevice] {
        devices
    }

    /// A name no earlier call gave, unique to the tenant.
    func freshName() -> String {
        names += 1
        return rig.tenant.name("Fresh name \(names)")
    }

    /// The corpus file `file`, written into the rig's folder on first use.
    func corpusFile(_ file: WorldFile) throws -> URL {
        if let url = files[file] {
            return url
        }
        let url = rig.folder.appending(path: file.fileName, directoryHint: .notDirectory)
        try KitFileCorpus.bytes(of: file).write(to: url)
        files[file] = url
        return url
    }

    /// Closes every nio peer the world started.
    func close() async {
        for peer in peers.values {
            await peer.stop()
        }
        for device in devices {
            await device.peer.stop()
        }
        peers = [:]
        devices = []
    }

    /// The extension folders of the world's nio peers: the kit's (the attachment download) and media's (nio's uploads).
    private static var extensions: [URL] {
        NioPeer.kitExtensions + [HarnessEnvironment.current.peersDirectory.appending(path: "media", directoryHint: .isDirectory)]
    }

    /// An encrypted room nio's bob creates, a direct chat when `direct`, inviting alice, who joins; bob syncs after, so
    /// his next send shares its room key with alice's device.
    private func encryptedRoom(direct: Bool) async throws -> RoomId {
        let bob = try await nio(.bob)
        let created = try await bob.peer.send(
            "create_room",
            [
                "name": .string(rig.tenant.name(direct ? "Direct chat" : "Encrypted room")), "encrypted": true, "is_direct": .bool(direct),
                "invite": [.string(world.alice.user.userID.rawValue)],
            ])
        let room = try created.decode(RoomId.self, at: "room_id")
        await rig.tenant.claim(room)
        try await request(.post, "/_matrix/client/v3/join/\(room.rawValue)", body: [:], as: world.alice.user)
        try await bob.syncOnce()
        return room
    }

    /// Plants `markers` (AA-G17): through nio's bob a message and a file in the plain room, his display name, the plain
    /// room's name and topic, and a room he creates and invites alice to with a reason; through alice at the server her
    /// own display name and the scratch rooms' names; and as bob at the server a public room in the directory whose name,
    /// topic and canonical alias hold markers, its name ending with the tenant's tag as every name it makes does, so
    /// `ToolArgument.directorySearchTerm` finds it. Returns the invitation's room.
    private func plant(_ markers: UntrustedMarkers) async throws -> RoomId {
        let bob = try await nio(.bob)
        let plain = world.plainRoom.rawValue
        _ = try await bob.peer.send(
            "send_event",
            ["room": .string(plain), "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(markers.text(.message))], "txn_id": "marker-message"])
        let file = markers.text(.fileName)
        _ = try await bob.peer.send(
            "send_event",
            [
                "room": .string(plain), "type": "m.room.message", "txn_id": "marker-file",
                "content": [
                    "msgtype": "m.file", "body": .string(file), "filename": .string(file), "url": .string("mxc://\(rig.tenant.serverName)/kitMarkerFile"),
                    "info": ["mimetype": "text/plain", "size": 12],
                ],
            ])
        try await nioRequest(bob, .put, "/_matrix/client/v3/rooms/\(plain)/state/m.room.name/", ["name": .string(markers.text(.roomName))])
        try await nioRequest(bob, .put, "/_matrix/client/v3/rooms/\(plain)/state/m.room.topic/", ["topic": .string(markers.text(.topic))])
        try await nioRequest(bob, .put, "/_matrix/client/v3/profile/\(world.bob.userID.rawValue)/displayname", ["displayname": .string(markers.text(.displayName))])
        let created = try await bob.peer.send("create_room", [:])
        let invitation = try created.decode(RoomId.self, at: "room_id")
        await rig.tenant.claim(invitation)
        try await nioRequest(
            bob, .post, "/_matrix/client/v3/rooms/\(invitation.rawValue)/invite",
            ["user_id": .string(world.alice.user.userID.rawValue), "reason": .string(markers.text(.invitationReason))])
        for (index, room) in world.scratchRooms.enumerated() {
            try await request(
                .put, "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.name/", body: ["name": .string(markers.text(.scratchRoomName) + " \(index + 1)")],
                as: world.alice.user)
        }
        let alice = world.alice.user
        try await request(
            .put, "/_matrix/client/v3/profile/\(alice.userID.rawValue)/displayname", body: ["displayname": .string(markers.text(.ownDisplayName))], as: alice)
        _ = try await createRoom([
            "name": .string("\(markers.text(.publicRoomName)) \(rig.tenant.name("Marker room"))"), "topic": .string(markers.text(.publicRoomTopic)),
            "preset": "public_chat", "visibility": "public", "room_alias_name": .string(rig.tenant.name(markers.text(.publicRoomAlias)).lowercased()),
        ])
        return invitation
    }

    /// One request of nio's `peer` at tuwunel with its own token, required to succeed.
    private func nioRequest(_ peer: NioPeer, _ method: HTTPMethod, _ path: String, _ body: JSONObject) async throws {
        let answer = try await peer.peer.send("raw_request", ["method": .string(method.rawValue), "path": .string(path), "body": .object(body)])
        let status = try answer.decode(Int.self, at: "status")
        guard (200..<300).contains(status) else {
            throw WorldPartsFailure.requestRefused(path: path, status: status)
        }
    }

    /// A room bob creates at the server with `body` (`createRoom`'s fields).
    private func createRoom(_ body: JSONObject) async throws -> RoomId {
        let created = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: .object(body)), as: world.bob)
            .requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        await rig.tenant.claim(room)
        return room
    }

    /// One request at tuwunel as `account`, required to succeed.
    private func request(_ method: HTTPMethod, _ path: String, body: JSONObject, as account: TestAccount) async throws {
        _ = try await rig.tenant.request(RawAdminRequest(method: method, path: path, body: .object(body)), as: account).requiring(status: 200..<300, path: path)
    }

    /// Bob's 30 messages in `room` through nio (encrypted where the room is): 23 plain texts, then a mention of alice,
    /// a reply, a thread reply, an edit, a reaction, an image and a long message, the last event the long message.
    private func seed(_ room: RoomId) async throws -> [SeededMessage] {
        let bob = try await nio(.bob)
        let tag = rooms.values.contains(room) ? "encrypted" : "plain"
        var messages: [SeededMessage] = []
        for number in 1...23 {
            let content: JSONObject = ["msgtype": "m.text", "body": .string("Seeded message \(number)")]
            messages.append(try await Self.send(.text, content, in: room, through: bob, transaction: "seed-\(tag)-\(messages.count)"))
        }
        let first = messages[0].eventID
        let alice = world.alice.user.userID.rawValue
        let rest: [(SeededKind, String, JSONObject)] = [
            (
                .mention, "m.room.message",
                [
                    "msgtype": "m.text", "body": .string("Hello \(alice)"), "format": "org.matrix.custom.html",
                    "formatted_body": .string("Hello <a href=\"https://matrix.to/#/\(alice)\">alice</a>"), "m.mentions": ["user_ids": [.string(alice)]],
                ]
            ),
            (.reply, "m.room.message", ["msgtype": "m.text", "body": "A reply", "m.relates_to": ["m.in_reply_to": ["event_id": .string(first)]]]),
            (
                .threadReply, "m.room.message",
                [
                    "msgtype": "m.text", "body": "In a thread",
                    "m.relates_to": ["rel_type": "m.thread", "event_id": .string(first), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(first)]],
                ]
            ),
            (
                .edit, "m.room.message",
                [
                    "msgtype": "m.text", "body": "* Seeded message 2, edited", "m.new_content": ["msgtype": "m.text", "body": "Seeded message 2, edited"],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": .string(messages[1].eventID)],
                ]
            ),
            (.reaction, "m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(first), "key": "👍"]]),
            (.image, "m.room.message", try await imageContent(room: room, through: bob)),
            (.long, "m.room.message", ["msgtype": "m.text", "body": .string(String(repeating: "A long seeded message. ", count: 200))]),
        ]
        for (kind, type, content) in rest {
            messages.append(try await Self.send(kind, type: type, content, in: room, through: bob, transaction: "seed-\(tag)-\(messages.count)"))
        }
        return messages
    }

    /// One seeded event bob sends through nio.
    private static func send(
        _ kind: SeededKind, type: String = "m.room.message", _ content: JSONObject, in room: RoomId, through bob: NioPeer, transaction: String
    ) async throws -> SeededMessage {
        let answer = try await bob.peer.send(
            "send_event", ["room": .string(room.rawValue), "type": .string(type), "content": .object(content), "txn_id": .string(transaction)])
        var body = ""
        if case .string(let text) = content["body"] {
            body = text
        }
        return SeededMessage(eventID: try answer.decode(String.self, at: "event_id"), kind: kind, body: body)
    }

    /// The content of an image event of the corpus JPEG that nio uploads (encrypted for an encrypted room).
    private func imageContent(room: RoomId, through bob: NioPeer) async throws -> JSONObject {
        let encrypted = rooms[.encryptedRoom] == room || rooms[.encryptedDirectChat] == room
        let file = try corpusFile(.jpeg)
        let size = try Data(contentsOf: file).count
        let upload = try await bob.peer.send(
            "ext_media_upload", ["path": .string(file.path(percentEncoded: false)), "encrypt": .bool(encrypted), "content_type": "image/jpeg"])
        var content: JSONObject = ["msgtype": "m.image", "body": "photo.jpg", "info": ["mimetype": "image/jpeg", "size": .number(JSONNumber(Int64(size)))]]
        if encrypted {
            content["file"] = try upload.member("file").value()
        } else {
            content["url"] = .string(try upload.decode(String.self, at: "content_uri"))
        }
        return content
    }
}

/// A fresh second device of alice's (agent access 17.3's pool): its login at tuwunel and nio logged in on it.
struct FreshDevice: Sendable {
    /// The device's login.
    let account: TestAccount
    /// nio on the device.
    let peer: NioPeer
}

/// One public room of the directory entries.
struct DirectoryEntry: Sendable, Equatable {
    /// The room.
    let room: RoomId
    /// Its name.
    let name: String
}

/// One of bob's seeded messages.
struct SeededMessage: Sendable, Equatable {
    /// Its event ID.
    let eventID: String
    /// What kind of message it is.
    let kind: SeededKind
    /// Its body, empty for a reaction.
    let body: String
}

/// The kinds of bob's seeded messages.
enum SeededKind: Sendable, Equatable {
    /// A plain text.
    case text
    /// A mention of alice (a pill and `m.mentions`).
    case mention
    /// A reply to the first message.
    case reply
    /// A thread reply under the first message.
    case threadReply
    /// An edit of the second message.
    case edit
    /// A reaction to the first message.
    case reaction
    /// An image of the corpus.
    case image
    /// A long text.
    case long
}

/// Why a world part could not be read.
enum WorldPartsFailure: Error, Equatable {
    /// The part makes no room of its own, or failed to record one.
    case partHasNoRoom(WorldPart)
    /// The server refused a request a part made through nio: its path and status.
    case requestRefused(path: String, status: Int)
}

extension WorldFile {
    /// The corpus file's name.
    var fileName: String {
        switch self {
        case .jpeg: "photo.jpg"
        }
    }
}
