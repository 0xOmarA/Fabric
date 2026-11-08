package import FabricCore
package import FabricJSON
internal import Foundation

/// The design corpus of DESIGN.md 5.2: real synced data on a local tuwunel, made by matrix-nio peers
/// (`Tests/Peers/design/` over the JSON-lines peer, with end-to-end encryption on), by raw requests of the harness
/// and by Fabric's own actions, so every message a render shows came through Fabric's sign-in, sync, decryption and
/// send paths.
///
/// The corpus runs after Fabric signed in and its device keys reached the server (`DesignScene.signIn()`), so the
/// peers encrypt for Fabric's device from their first message. Each row records what Fabric's store must hold
/// afterwards in the manifest, which `designCorpusSeedsEveryListedState` checks against the store, so a render can
/// never pass on absent data.
package actor DesignCorpus {
    /// The server.
    package let instance: TuwunelInstance
    /// The proxy in front of it, for the rows that fault requests.
    package let proxy: FaultProxy
    /// Fabric's actions.
    package let fabric: any CorpusFabric
    /// What was seeded so far.
    package internal(set) var manifest = CorpusManifest()
    /// The nio peers, by person.
    private var peers: [CorpusPerson: NioPeer] = [:]
    /// Further nio devices (a second Priya device).
    private var extraPeers: [NioPeer] = []
    /// The corpus's own nio peer host, launched with the first peer: a design run stops every process it started
    /// (DESIGN.md 5.4 step 7), which the process-wide host, shared with other tests, never does.
    private var peerHost: PeerHost?
    /// The processes the corpus started.
    package internal(set) var processes: [StartedProcess] = []
    /// The run's suffix, which makes every localpart unique on a template-cloned server.
    private let suffix: String
    /// The rows already seeded.
    private var seeded: Set<CorpusRow> = []
    /// The proxy rules that keep Fabric's sends into Bob's DM refused (row 3), removed when the corpus stops.
    var failedSendRules: [ProxyRuleID] = []
    /// The fixture pages' servers (row 6).
    var fixtureServers: [CorpusFixtureServer] = []

    /// A corpus on `instance` behind `proxy`, `fabric` acting as `me`, signed in as `me`.
    package init(instance: TuwunelInstance, proxy: FaultProxy, me: TestAccount, fabric: any CorpusFabric) {
        self.instance = instance
        self.proxy = proxy
        self.fabric = fabric
        suffix = String(UUID().uuidString.prefix(4).lowercased())
        manifest.people[.me] = me
    }

    /// Seeds `rows` (and the rows they build on) in table order and returns the manifest.
    package func seed(_ rows: [CorpusRow]) async throws(CorpusFailure) -> CorpusManifest {
        for row in Self.withPrerequisites(rows) where !seeded.contains(row) {
            try await seed(row)
            seeded.insert(row)
        }
        return manifest
    }

    /// Stops every peer and fixture server the corpus started and removes its proxy rules.
    package func stop() async {
        for peer in Array(peers.values) + extraPeers {
            await peer.stop()
        }
        await peerHost?.stop()
        peerHost = nil
        for server in fixtureServers {
            await server.stop()
        }
        for rule in failedSendRules {
            try? await proxy.removeRule(rule)
        }
        peers = [:]
        extraPeers = []
        fixtureServers = []
        failedSendRules = []
    }

    /// `rows` with the rows each builds on, in table order. People are registered on first use, so a row never needs
    /// row 1, which adds the 60 members and the second Fabric account.
    static func withPrerequisites(_ rows: [CorpusRow]) -> [CorpusRow] {
        var all = Set(rows)
        if all.contains(.polls) || all.contains(.undecryptable) {
            all.insert(.designReview)
        }
        if all.contains(.tags) {
            all.formUnion([.aliceDirect, .bobDirect, .designReview, .weekendClimbing])
        }
        return all.sorted()
    }

    /// Seeds one row.
    private func seed(_ row: CorpusRow) async throws(CorpusFailure) {
        switch row {
        case .accounts: try await seedAccounts()
        case .aliceDirect: try await seedAliceDirect()
        case .bobDirect: try await seedBobDirect()
        case .designReview: try await seedDesignReview()
        case .polls: try await seedPolls()
        case .weekendClimbing: try await seedWeekendClimbing()
        case .community: try await seedCommunity()
        case .spaces: try await seedSpaces()
        case .invites: try await seedInvites()
        case .tags: try await seedTags()
        case .accountData: try await seedAccountData()
        case .upgrade: try await seedUpgrade()
        case .announcements: try await seedAnnouncements()
        case .knock: try await seedKnock()
        case .undecryptable: try await seedUndecryptable()
        case .priyaDirect: try await seedPriyaDirect()
        case .delays: seedProducible(.delays, [.delayedSend, .throttledUpload, .offline])
        case .federation: seedProducible(.federation, [.remoteJoin502, .aclRefusal, .remoteDirectory502])
        case .health: seedProducible(.health, [.softLogout, .notificationsDenied, .diskFull])
        case .largeAccount: try await seedLargeAccount()
        case .signInVariants: seedProducible(.signInVariants, [.passwordSignIn, .oauthSignIn, .singleSignOn, .registration])
        }
    }

    // MARK: - People and peers

    /// `person`'s account, registered with its display name on first use.
    func account(_ person: CorpusPerson) async throws(CorpusFailure) -> TestAccount {
        if let known = manifest.people[person] {
            return known
        }
        let account = try await harness { () async throws(HarnessFailure) -> TestAccount in
            let account = try await CorpusRegistration.register(localpart: "\(person.localpart)-\(suffix)", on: instance)
            try await CorpusRegistration.setDisplayName(person.displayName, of: account, on: instance)
            return account
        }
        manifest.people[person] = account
        return account
    }

    /// `person`'s nio peer, started on first use with the design, EI, sync and media extensions.
    func peer(_ person: CorpusPerson) async throws(CorpusFailure) -> NioPeer {
        if let known = peers[person] {
            return known
        }
        let account = try await account(person)
        let peer = try await startPeer(account)
        peers[person] = peer
        return peer
    }

    /// A nio peer of `account`, recorded among the corpus's processes.
    private func startPeer(_ account: TestAccount) async throws(CorpusFailure) -> NioPeer {
        let folder = HarnessEnvironment.current.peersDirectory
        let extensions = ["design", "EI", "sync", "media"].map { folder.appending(path: $0, directoryHint: .isDirectory) }
        let peer = try await harness { () async throws(HarnessFailure) -> NioPeer in
            try await NioPeer.start(account: account, homeserver: instance.serverURL, extensions: extensions, on: try await ownPeerHost())
        }
        processes.append(StartedProcess(name: "nio \(account.userID.rawValue)", processIdentifier: peer.peer.process.processIdentifier))
        return peer
    }

    /// The corpus's peer host, launched on first use.
    private func ownPeerHost() async throws(HarnessFailure) -> PeerHost {
        if let peerHost {
            return peerHost
        }
        let launched = try await PeerHost.launch()
        if let peerHost {
            /* Another peer of this corpus launched one while this launch ran; one host is enough. */
            await launched.stop()
            return peerHost
        }
        peerHost = launched
        return launched
    }

    /// A second device of `person`, logged in with the password, as its own nio peer.
    func secondDevice(of person: CorpusPerson) async throws(CorpusFailure) -> NioPeer {
        let account = try await account(person)
        let path = "/_matrix/client/v3/login"
        let device = try await harness { () async throws(HarnessFailure) -> TestAccount in
            let root = try await instance.request(
                RawAdminRequest(
                    method: .post, path: path,
                    body: [
                        "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                        "password": .string(account.password), "initial_device_display_name": "Second device",
                    ]), as: nil
            ).requiring(status: 200..<300, path: path).document().root
            do {
                return TestAccount(
                    userID: account.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"),
                    accessToken: try root.decode(String.self, at: "access_token"), password: account.password)
            } catch {
                throw .malformed(what: "login answer", reason: "\(error)")
            }
        }
        let peer = try await startPeer(device)
        extraPeers.append(peer)
        return peer
    }

    // MARK: - Raw operations

    /// A raw request as `person`, its JSON answer's root.
    func raw(_ person: CorpusPerson, _ method: HTTPMethod, _ path: String, _ body: JSONValue? = nil) async throws(CorpusFailure) -> JSONView {
        let account = try await account(person)
        return try await harness { () async throws(HarnessFailure) -> JSONView in
            let answer = try await instance.request(RawAdminRequest(method: method, path: path, body: body), as: account).requiring(status: 200..<300, path: path)
            return try answer.document().root
        }
    }

    /// Creates a room as `creator` with `options`, invites `invited`, and records it as `role`.
    func createRoom(_ role: CorpusRoom, by creator: CorpusPerson, _ options: RoomOptions, invite invited: [CorpusPerson] = []) async throws(CorpusFailure)
        -> RoomId
    {
        var users: [JSONValue] = []
        for person in invited {
            users.append(.string(try await account(person).userID.rawValue))
        }
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "preset", value: .string(options.visibility == .publicRoom ? "public_chat" : "private_chat")),
            JSONObject.Member(key: "visibility", value: .string(options.visibility == .publicRoom ? "public" : "private")),
            JSONObject.Member(key: "invite", value: .array(users)),
            JSONObject.Member(key: "initial_state", value: .array(options.initialState + (options.encryption == .encrypted ? [Self.encryptionState] : []))),
        ]
        if let name = options.name {
            members.append(JSONObject.Member(key: "name", value: .string(name)))
        }
        if let topic = options.topic {
            members.append(JSONObject.Member(key: "topic", value: .string(topic)))
        }
        if options.direct == .direct {
            members.append(JSONObject.Member(key: "is_direct", value: true))
        }
        if let type = options.creationType {
            members.append(JSONObject.Member(key: "creation_content", value: ["type": .string(type)]))
        }
        if let overrides = options.powerLevels {
            members.append(JSONObject.Member(key: "power_level_content_override", value: overrides))
        }
        let answer = try await raw(creator, .post, "/_matrix/client/v3/createRoom", .object(JSONObject(members: members)))
        let room = try decoded("createRoom answer") { () throws(JSONDecodingError) in try answer.decode(RoomId.self, at: "room_id") }
        manifest.rooms[role] = room
        return room
    }

    /// Joins `room` as `person` over the raw API.
    func join(_ person: CorpusPerson, _ room: RoomId) async throws(CorpusFailure) {
        _ = try await raw(person, .post, "/_matrix/client/v3/join/\(CorpusRegistration.escaped(room.rawValue))", [:])
    }

    /// Sends a state event as `person`.
    func state(_ person: CorpusPerson, in room: RoomId, type: String, key: String = "", content: JSONValue) async throws(CorpusFailure) {
        let path = "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/state/\(type)/\(CorpusRegistration.escaped(key))"
        _ = try await raw(person, .put, path, content)
    }

    /// Sends a plain event as `person` over the raw API (unencrypted rooms only).
    func rawSend(_ person: CorpusPerson, in room: RoomId, type: String = "m.room.message", content: JSONValue) async throws(CorpusFailure) -> EventId {
        let path = "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/send/\(type)/\(UUID().uuidString)"
        let answer = try await raw(person, .put, path, content)
        return try decoded("send answer") { () throws(JSONDecodingError) in try answer.decode(EventId.self, at: "event_id") }
    }

    /// Joins `room` as Fabric through its own membership command and waits until Fabric's store holds the join.
    func fabricJoin(_ room: RoomId) async throws(CorpusFailure) {
        let server: ServerName
        do {
            server = try ServerName(instance.serverName)
        } catch {
            throw .unexpectedAnswer("server name \(instance.serverName): \(error)")
        }
        try await fabric.join(room, via: server)
    }

    /// Sends text as `person`'s nio peer (encrypted when the room is), after a sync so the peer knows every member's
    /// devices, Fabric's included.
    func say(_ person: CorpusPerson, _ text: String, in room: RoomId) async throws(CorpusFailure) -> EventId {
        try await send(person, type: "m.room.message", content: ["msgtype": "m.text", "body": .string(text)], in: room)
    }

    /// Sends an event as `person`'s nio peer.
    func send(_ person: CorpusPerson, type: String, content: JSONValue, in room: RoomId) async throws(CorpusFailure) -> EventId {
        let peer = try await peer(person)
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.syncOnce()
            return try await peer.peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
        }
        return try decoded("send_event answer") { () throws(JSONDecodingError) in try answer.decode(EventId.self, at: "event_id") }
    }

    /// Sends one media event as `person`'s nio peer (`ext_design_send_media`).
    func sendMedia(_ person: CorpusPerson, _ media: CorpusMedia, in room: RoomId) async throws(CorpusFailure) -> EventId {
        let peer = try await peer(person)
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.syncOnce()
            return try await peer.peer.send("ext_design_send_media", media.arguments(room: room))
        }
        return try decoded("send_media answer") { () throws(JSONDecodingError) in try answer.decode(EventId.self, at: "event_id") }
    }

    /// Sends `content` of `type` from Fabric and returns the event's ID, which `witness`'s peer finds by the corpus
    /// marker the content carries.
    func fabricSend(type: String, content: JSONObject, in room: RoomId, witness: CorpusPerson) async throws(CorpusFailure) -> EventId {
        let marker = UUID().uuidString
        let marked = JSONObject(members: content.members + [JSONObject.Member(key: "app.fabric.corpus", value: .string(marker))])
        try await fabric.send(type: type, content: marked, in: room)
        let peer = try await peer(witness)
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_design_find", ["marker": .string(marker), "room": .string(room.rawValue)])
        }
        return try decoded("find answer") { () throws(JSONDecodingError) in try answer.decode(EventId.self, at: "event_id") }
    }

    /// Sends text from Fabric.
    func fabricSay(_ text: String, in room: RoomId, witness: CorpusPerson) async throws(CorpusFailure) -> EventId {
        try await fabricSend(type: "m.room.message", content: JSONObject(members: [.init(key: "msgtype", value: "m.text"), .init(key: "body", value: .string(text))]), in: room, witness: witness)
    }

    /// Lets a peer sync once, so it sees memberships made since its last sync.
    func sync(_ person: CorpusPerson) async throws(CorpusFailure) {
        let peer = try await peer(person)
        _ = try await harness { () async throws(HarnessFailure) in try await peer.syncOnce() }
    }

    /// Runs a harness operation, mapping its failure.
    func harness<Value>(_ body: () async throws(HarnessFailure) -> Value) async throws(CorpusFailure) -> Value {
        do {
            return try await body()
        } catch {
            throw .harness(error)
        }
    }

    /// Decodes a peer's or the server's answer, mapping the failure.
    func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(CorpusFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .unexpectedAnswer("\(what): \(error)")
        }
    }

    /// The room recorded as `role`, or a failure naming it.
    func room(_ role: CorpusRoom) throws(CorpusFailure) -> RoomId {
        guard let room = manifest.rooms[role] else {
            throw .missingRoom("\(role)")
        }
        return room
    }

    /// Records `expectation` for `row`.
    func expect(_ expectation: CorpusExpectation, for row: CorpusRow) {
        manifest.expect(expectation, for: row)
    }

    /// The row of states produced at render time.
    private func seedProducible(_ row: CorpusRow, _ scenarios: [CorpusScenario]) {
        for scenario in scenarios {
            expect(.producible(scenario), for: row)
        }
    }

    /// The `m.room.encryption` initial state of an encrypted room.
    static let encryptionState: JSONValue = ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]
}

/// What a room is created with.
package struct RoomOptions: Sendable {
    /// Its name, or none (direct chats).
    var name: String?
    /// Its topic.
    var topic: String?
    /// Whether it is encrypted.
    var encryption: RoomEncryption = .plain
    /// Whether it is public.
    var visibility: RoomVisibility = .privateRoom
    /// Whether the creator marks it direct for the invitees.
    var direct: RoomDirectness = .group
    /// `creation_content.type` (`m.space`).
    var creationType: String?
    /// Further initial state.
    var initialState: [JSONValue] = []
    /// A power-level content override.
    var powerLevels: JSONValue?
}

/// Whether a corpus room is public.
package enum RoomVisibility: Sendable, Equatable {
    /// Private, invite only.
    case privateRoom
    /// Public, in the directory.
    case publicRoom
}

/// Whether a corpus room is a direct chat.
package enum RoomDirectness: Sendable, Equatable {
    /// A group or named room.
    case group
    /// A direct chat (`is_direct` on the invite).
    case direct
}

/// One media item a peer sends (`ext_design_send_media`).
package struct CorpusMedia: Sendable {
    /// `image`, `file`, `audio` or `sticker`.
    let kind: String
    /// The file name and body.
    let name: String
    /// Whether the room is encrypted, so the file is.
    let encryption: RoomEncryption
    /// The image size.
    var width = 640
    /// The image size.
    var height = 480
    /// The image's colour.
    var colour: [Int] = [90, 120, 200]
    /// Further content keys.
    var extra: JSONValue = [:]

    /// The command's arguments for `room`.
    func arguments(room: RoomId) -> JSONValue {
        [
            "room": .string(room.rawValue), "kind": .string(kind), "name": .string(name), "encrypted": .bool(encryption == .encrypted),
            "width": .number(JSONNumber(width)), "height": .number(JSONNumber(height)), "colour": .array(colour.map { .number(JSONNumber($0)) }),
            "extra": extra,
        ]
    }
}

/// Fabric's own actions in the corpus (DESIGN.md 5.2 "Fabric's composer", "Fabric's own actions", "Fabric's
/// account-data writes"), performed by the test side through the production composition's command and send paths.
package protocol CorpusFabric: Sendable {
    /// Fabric's device ID, which a peer withholds a room key from (row 15).
    var deviceIdentifier: String { get }
    /// Joins `room` through Fabric's membership command and waits until Fabric's store holds the join.
    func join(_ room: RoomId, via server: ServerName) async throws(CorpusFailure)
    /// Sends `content` of `type` into `room` through Fabric's send path.
    func send(type: String, content: JSONObject, in room: RoomId) async throws(CorpusFailure)
    /// Reacts to `event` with `key`.
    func react(to event: EventId, in room: RoomId, with key: String) async throws(CorpusFailure)
    /// Redacts Fabric's own `event`.
    func redact(_ event: EventId, in room: RoomId) async throws(CorpusFailure)
    /// Tags `room` with `tag` (`m.favourite`, `m.lowpriority`).
    func tag(_ room: RoomId, _ tag: String) async throws(CorpusFailure)
    /// Lists `room` as a direct chat with `user` in `m.direct`.
    func markDirect(_ room: RoomId, with user: UserId) async throws(CorpusFailure)
    /// Records one use of `emoji` in `m.recent_emoji`.
    func useEmoji(_ emoji: String) async throws(CorpusFailure)
    /// Enables the image pack under `stateKey` of `room` for every room (`m.image_pack.rooms`).
    func enableImagePack(in room: RoomId, stateKey: String) async throws(CorpusFailure)
    /// Waits until Fabric's store holds a published identity (a master key) of `user`.
    func waitForIdentity(of user: UserId) async throws(CorpusFailure)
    /// Waits until Fabric's store holds `user`'s identity as verified and since changed (EI's
    /// `verifiedThenChanged`): Fabric learned an identity reset, so its trust policy holds a send to `user` back.
    func waitForChangedIdentity(of user: UserId) async throws(CorpusFailure)
    /// Accepts the verification request of `transaction` from the sheet the window shows for it.
    func acceptVerification(_ transaction: String) async throws(CorpusFailure)
    /// Confirms the codes of the verification `transaction` once its sheet compares them.
    func confirmVerificationCodes(_ transaction: String) async throws(CorpusFailure)
    /// Waits until the verification `transaction` ended verified.
    func confirmVerification(_ transaction: String) async throws(CorpusFailure)
    /// Signs in `account` as a second account of this Mac, through the sign-in form's model with its password.
    func signInSecondAccount(_ account: TestAccount, on server: String) async throws(CorpusFailure)
}
