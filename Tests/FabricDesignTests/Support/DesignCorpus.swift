import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation

/// The design corpus of DESIGN.md 5.2 on the scene's in-process worlds: the cast registered on `example.org` and
/// `example.net`, their `InProcessPeer`s sending through FabricCrypto (Olm sessions, Megolm room keys over to-device),
/// and Fabric's own actions through the shown account's production paths (the window's `RoomActions` for joins, the
/// account's send path for Noor's messages, its shared-document edits for `m.direct`), so every message a render shows
/// reached the window through Fabric's sync, decryption and send code.
///
/// Time is chosen, not taken from a wall clock: the worlds stamp each event with their clock, which the corpus moves
/// between events (`at(_:)`), from Monday 2026-10-26 09:00 UTC (the worlds' epoch) to Wednesday 09:53; `finish()` moves it
/// to the renders' "now", Wednesday 10:00. Each row records what Fabric's store must hold afterwards in `manifest`.
///
/// `builtRows` lists the rows the corpus builds beside Noor's conversations and `ownSceneRows` the rows built in a scene
/// of their own; each part of each row (`RowPart`) is made by the shared corpus, by a scene of its own, or owed with its
/// owner (`RowPart.coverage`), and every step records the parts it made (`CorpusManifest.made(_:)`), which
/// `designCorpusSeedsEveryListedState` checks part by part. A scene seeds only the parts its checks read (`CorpusPart`).
/// Photos, files, stickers and previews are hosted on their sender's world (`DesignCorpus+Media.swift`).
@MainActor
final class DesignCorpus {
    /// The rows this corpus builds.
    static let builtRows: [CorpusRow] = [
        .cast, .aliceDirect, .bobDirect, .designReview, .polls, .glassExperiments, .community, .spaces, .invites, .tags, .accountData, .upgrade,
        .announcements, .knock, .undecryptable, .priyaDirect, .delays, .federation, .health, .heldRooms, .calls,
    ]

    /// The rows built only in scenes of their own: row 21's sign-in variants (`signIn(_:)`) and row 24's guest
    /// (`seedGuest()`). Row 20's large account is W14.17b's, on `DesignCorpusTemplate` (CR-W14-63).
    static let ownSceneRows: [CorpusRow] = [.signInVariants, .guest]

    /// The scene.
    let scene: DesignScene
    /// Noor's session.
    let session: AccountSession
    /// What was seeded.
    var manifest = CorpusManifest()
    /// The peers, by person.
    private var peers: [CorpusPerson: InProcessPeer] = [:]
    /// How the cast publish cross-signing identities and whether Noor has already checked them.
    var senders = CorpusSenders.crossSigned
    /// The people whose identity their own row publishes, so their peers are made without one.
    private var publishedByTheirRow: Set<CorpusPerson> = []
    /// Each person's first device.
    var accounts: [CorpusPerson: ModelAccount] = [:]
    /// Noor's latest message in each room, for the receipts that read it.
    private var lastOfNoor: [RoomId: EventId] = [:]
    /// The second devices of the people who have one, and their accounts.
    private var secondDevices: [CorpusPerson: InProcessPeer] = [:]
    /// The accounts of the second devices.
    private var secondAccounts: [CorpusPerson: ModelAccount] = [:]
    /// The events later steps refer to (a thread's root, a reaction's target, a pinned message), by the line's key.
    var events: [String: EventId] = [:]
    /// The 60 members `@m01` to `@m60` on `example.org`, by number (row 7).
    var members: [Int: ModelAccount] = [:]
    /// The profile photos of the photographed people, by person (row 1).
    var avatars: [CorpusPerson: String] = [:]
    /// The seed of the next file's attachment key, counted up so each file has its own key, the same every build.
    var fileSeed: UInt64 = 0
    /// The URIs of the sticker pack's images (row 11).
    var stickers: [String] = []
    /// The server's notices account (row 19), once registered.
    var noticesAccount: ModelAccount?
    /// The parts a seeding leaves out although their rows are seeded: a render that reads none of them (row 1's
    /// conversations do not draw the further accounts, which only W14.3's account tile shows; row 19's banners read
    /// neither the catch-up's 3,204 messages nor its gap) seeds only the slice of its row it draws.
    private(set) var skipped: Set<RowPart> = []

    /// A corpus over `scene`, acting as Noor through `session`.
    init(scene: DesignScene, session: AccountSession) {
        self.scene = scene
        self.session = session
        accounts[.noor] = scene.noorAccount
    }

    /// The corpus of a scene cloned from a template (`DesignCorpusTemplate`), acting as Noor through `session`: what
    /// `seeded` kept of the template's corpus, its people's peers forked onto `scene`'s worlds (each a copy of the
    /// template's device, its keys, sessions and rooms, talking to the fork from its next `/sync`), so a later step of the
    /// scene acts on the clone as the template's own corpus would have.
    init(scene: DesignScene, session: AccountSession, forking seeded: CorpusSnapshot) async throws {
        self.scene = scene
        self.session = session
        manifest = seeded.manifest
        senders = seeded.senders
        publishedByTheirRow = seeded.publishedByTheirRow
        accounts = seeded.accounts
        lastOfNoor = seeded.lastOfNoor
        secondAccounts = seeded.secondAccounts
        events = seeded.events
        members = seeded.members
        avatars = seeded.avatars
        fileSeed = seeded.fileSeed
        stickers = seeded.stickers
        noticesAccount = seeded.noticesAccount
        skipped = seeded.skipped
        for (person, peer) in seeded.peers {
            peers[person] = await peer.fork(over: try world(of: person).server)
        }
        for (person, peer) in seeded.secondDevices {
            secondDevices[person] = await peer.fork(over: try world(of: person).server)
        }
        try await resumeTyping()
    }

    /// The typing the template's corpus left (row 3's Bob), told to the clone's app again: typing reaches an app as an
    /// ephemeral event of its sync, which the template's app took before it quit and the clone's store does not keep, so
    /// each typist's device tells the forked world it stopped and started again, as a client that reconnects does, and the
    /// corpus settles until the clone's account reads them typing.
    private func resumeTyping() async throws {
        for (_, expectations) in manifest.expectations {
            for case .typing(let user, let room) in expectations {
                guard let (person, account) = accounts.first(where: { $0.value.userId == user }) else {
                    throw CorpusFailure.world("no account of \(user) to type with")
                }
                let world = try self.world(of: person)
                let path = "rooms/\(Self.segment(room.rawValue))/typing/\(Self.segment(user.rawValue))"
                _ = try await request(account, on: world, .put, path, body: ["typing": false])
                _ = try await request(account, on: world, .put, path, body: ["typing": true, "timeout": .number(JSONNumber(Self.bobTypingTimeout))])
                let ephemeral = session.surface.ephemeral
                try await scene.settle("\(user) typing in the clone") { ephemeral.snapshot().typing[room]?.contains(user) == true }
            }
        }
    }

    /// What this corpus holds once it seeded, for a template to give its clones: the manifest, the people's accounts
    /// and peers, the events later steps refer to. The peers stay bound to this corpus's worlds; a clone forks them.
    func snapshot() -> CorpusSnapshot {
        CorpusSnapshot(
            manifest: manifest, senders: senders, publishedByTheirRow: publishedByTheirRow, peers: peers, accounts: accounts, lastOfNoor: lastOfNoor,
            secondDevices: secondDevices, secondAccounts: secondAccounts, events: events, members: members, avatars: avatars, fileSeed: fileSeed,
            stickers: stickers, noticesAccount: noticesAccount, skipped: skipped)
    }

    /// Seeds whole `rows` (Design Review's three parts for row 4) and what they build on; the manifest.
    func seed(_ rows: [CorpusRow] = DesignCorpus.builtRows) async throws -> CorpusManifest {
        try await seed(parts: rows.map(CorpusPart.row), entering: true)
    }

    /// Seeds `asked` and the parts they build on, and settles until Fabric's store holds every expectation; the
    /// manifest. People are registered when a row first needs them, and row 1 registers the whole cast. Each row first
    /// makes its room on Monday morning; then every row's events are replayed in one time order, so the worlds' clock
    /// only moves forward and each event carries its own instant. With `states`, each render-time row's states are
    /// entered and left once the store holds the rest (`checkStates(of:)`); a render enters the one it draws itself.
    /// The parts in `skipping` are left out of their rows (only row 1's further accounts and row 19's catch-up can be).
    func seed(parts asked: [CorpusPart], entering states: Bool = true, skipping: Set<RowPart> = []) async throws -> CorpusManifest {
        skipped = skipping
        let selection = CorpusSelection(asked)
        let rows = selection.rows
        publishedByTheirRow = rows.contains(.priyaDirect) ? [.priya] : []
        try await shareKeysWithPeopleWithoutCrossSigning()
        manifest.people[.noor] = try UserId(CorpusPerson.noor.userID)
        if rows.contains(.cast) {
            try await seedCast()
            if !skipping.contains(.furtherAccounts) {
                try await signInFurtherAccounts()
            }
        }
        var steps: [CorpusStep] = []
        for row in Self.builtRows where rows.contains(row) {
            switch row {
            case .aliceDirect: steps += try await setUpAliceDirect()
            case .designReview: steps += try await setUpDesignReview()
            case .glassExperiments: steps += try await setUpGlassExperiments()
            case .bobDirect: steps += bobDirectSteps()
            case .polls: steps += pollSteps()
            case .community: steps += communitySteps()
            case .spaces: steps += spaceSteps()
            case .invites: steps += inviteSteps()
            case .tags: steps += tagSteps()
            case .accountData: steps += accountDataSteps()
            case .upgrade: steps += upgradeSteps()
            case .announcements: steps += announcementSteps()
            case .knock: steps += knockSteps()
            case .undecryptable: steps += undecryptableSteps()
            case .heldRooms: steps += heldRoomSteps()
            case .health: steps += healthSteps()
            case .delays: steps += delaySteps()
            case .priyaDirect: steps += priyaDirectSteps()
            case .calls: steps += callSteps()
            default: break
            }
        }
        /* A row that only builds on Design Review's room (the polls, the pack, the undecryptable message) needs the
           room and its conversation, not row 4's relations and files. */
        if selection.designReview.contains(.relations) {
            steps += designReviewRelationSteps()
        }
        if selection.designReview.contains(.files) {
            steps += designReviewFileSteps()
        }
        let ordered = steps.enumerated().sorted { ($0.element.line.at, $0.offset) < ($1.element.line.at, $1.offset) }.map(\.element)
        for step in ordered {
            try await replay(step)
        }
        if rows.contains(.cast) {
            try expectCastNames()
        }
        try await at(CorpusTime.now)
        if senders == .verified {
            try await recordCheckedPeerIdentities()
        }
        let session = session
        let manifest = manifest
        let scene = scene
        do {
            try await scene.settle("every seeded row in Fabric's store") {
                (try? await CorpusPresence.unmet(manifest, in: session, scene: scene).isEmpty) ?? false
            }
        } catch DesignSceneFailure.rested {
            /* At rest with a row short: name what Fabric's store lacks, which the clock's report does not. */
            throw CorpusFailure.unmet("\(try await CorpusPresence.unmet(manifest, in: session, scene: scene))")
        }
        for row in Self.builtRows where states && rows.contains(row) && row.isRenderTimeState {
            try await checkStates(of: row)
        }
        if rows.contains(.calls) {
            try await checkCalls()
        }
        return self.manifest
    }

    /// The parts a row builds on: the polls, the pack and the undecryptable messages live in Design Review, whose room
    /// and conversation they need; the cast's names are read in Design Review and Alice's DM; the space Fabric Design
    /// holds Design Review and Glass Experiments; row 10's draft is in Fabric Community.
    nonisolated static func requirements(of row: CorpusRow) -> [CorpusPart] {
        switch row {
        case .cast: [.designReview(.conversation), .row(.aliceDirect)]
        case .polls, .undecryptable, .accountData: [.designReview(.conversation)]
        case .spaces: [.designReview(.conversation), .row(.glassExperiments)]
        case .tags: [.row(.community)]
        case .calls: [.row(.aliceDirect)]
        default: []
        }
    }

    /// Sends one step's message at its instant (or, for a receipt, reads Noor's latest message there; for an action,
    /// runs it), recording the expectation the step asks for.
    private func replay(_ step: CorpusStep) async throws {
        try await at(step.line.at)
        switch (step.line.from, step.kind) {
        case (_, .action(let action)):
            try await action()
        case (.noor, _):
            let room = try step.inRoom()
            let event = try await noorSends(step.line.text, in: room)
            lastOfNoor[room] = event
            if let key = step.line.key {
                events[key] = event
            }
        case (let person, .receipt):
            let room = try step.inRoom()
            if let last = lastOfNoor[room] {
                try await receipt(of: person, reading: last, in: room)
                manifest.made(.aliceReadReceipt)
            }
        case (let person, .message(let expectation)):
            let room = try step.inRoom()
            let event = try await peerSends(step.line.text, from: person, in: room)
            if let key = step.line.key {
                events[key] = event
            }
            switch expectation {
            case .decrypted: manifest.expect(.decrypted(event, in: room), for: step.row)
            case .stored: manifest.expect(.event(event, in: room), for: step.row)
            case .none: break
            }
        }
    }

    // MARK: Rows

    /// Row 1: the cast on both worlds, each with a peer whose device keys and one-time keys are on its server.
    private func seedCast() async throws {
        for person in CorpusPerson.homePeople + [.elodie, .avaNet] {
            _ = try await peer(person)
        }
        manifest.made(.cast)
        if !avatars.isEmpty {
            manifest.made(.castPhotos)
        }
    }

    /// Row 1's expectations, once the rooms exist: each person of Design Review under their own name there.
    private func expectCastNames() throws {
        guard let room = manifest.rooms[.designReview] else {
            return
        }
        for person in [CorpusPerson.ava, .ben, .maya, .priya, .alice, .chloe, .bob] {
            manifest.expect(.member(try user(person), named: person.displayName, in: room), for: .cast)
            if Self.photographed.contains(person) {
                manifest.expect(.memberPhoto(try user(person), in: room), for: .cast)
            }
        }
    }

    /// Row 2: the encrypted DM with Alice Chen, Alice verified by SAS through the window's sheet, 20 messages in runs over
    /// two days, Noor's last one read by Alice at 9:41.
    private func setUpAliceDirect() async throws -> [CorpusStep] {
        try await at(CorpusTime.monday(hour: 9, minute: 2))
        let alice = try await peer(.alice)
        let room = try await alice.createRoom(inviting: [try user(.noor)], encrypted: true)
        manifest.rooms[.aliceDirect] = room
        try await setDisplayName(of: .alice, in: room)
        try await noorAccepts(room)
        try await markDirect(room, with: .alice)
        manifest.expect(.encrypted(room), for: .aliceDirect)
        manifest.expect(.direct(room), for: .aliceDirect)
        manifest.expect(.member(try user(.alice), named: CorpusPerson.alice.displayName, in: room), for: .aliceDirect)
        manifest.made(.aliceDirect)
        /* Alice verified by SAS through the window's sheet as soon as the DM is made, before the next row's room; a corpus
           whose people publish no identity has no master key of Alice's to verify. */
        if senders != .identityless {
            try await verifyBySas(.alice)
            manifest.expect(.identityVerified(try user(.alice)), for: .aliceDirect)
            manifest.made(.aliceVerifiedBySAS)
        }
        manifest.made(.aliceRuns)
        let lines = CorpusText.aliceConversation
        let messages = lines.enumerated().map { index, line in
            CorpusStep(row: .aliceDirect, room: room, line: line, kind: .message(index < 2 || index == lines.count - 1 ? .decrypted : .none))
        }
        let read = CorpusStep(row: .aliceDirect, room: room, line: CorpusLine(from: .alice, at: CorpusTime.wednesday(hour: 9, minute: 41), text: ""), kind: .receipt)
        return messages + [aliceDirectPhotoStep(), read]
    }

    /// Row 4: `#design-review`, encrypted and invite-only, eight members, with a conversation across Tuesday and Wednesday
    /// (a mention of Noor, a code block, a link, Noor's two-message run).
    private func setUpDesignReview() async throws -> [CorpusStep] {
        try await at(CorpusTime.monday(hour: 9, minute: 3))
        let ava = try await peer(.ava)
        let members: [CorpusPerson] = [.ben, .maya, .priya, .alice, .chloe, .bob]
        let room = try await ava.createRoom(inviting: try ([.noor] + members).map(user), encrypted: true)
        manifest.rooms[.designReview] = room
        try await putState(as: .ava, in: room, type: "m.room.name", content: ["name": "Design Review"])
        try await putState(as: .ava, in: room, type: "m.room.topic", content: ["topic": "Reviews of the window shell and its cards"])
        try await setDisplayName(of: .ava, in: room)
        for person in members {
            let member = try await peer(person)
            try await member.sync()
            try await member.join(room)
            try await setDisplayName(of: person, in: room)
        }
        try await noorAccepts(room)
        manifest.expect(.room(room, named: "Design Review"), for: .designReview)
        manifest.expect(.encrypted(room), for: .designReview)
        manifest.expect(.member(try user(.ben), named: CorpusPerson.ben.displayName, in: room), for: .designReview)
        manifest.made(.designReviewConversation)
        return CorpusText.designReview.map { CorpusStep(row: .designReview, room: room, line: $0, kind: .message(.decrypted)) }
    }

    /// Row 6: `#glass-experiments`, unencrypted and public, four members, messages that match "glass".
    private func setUpGlassExperiments() async throws -> [CorpusStep] {
        try await at(CorpusTime.monday(hour: 9, minute: 4))
        let maya = try await peer(.maya)
        let room = try await maya.createRoom(inviting: [try user(.noor), try user(.ben), try user(.priya)], encrypted: false)
        manifest.rooms[.glassExperiments] = room
        try await putState(as: .maya, in: room, type: "m.room.name", content: ["name": "Glass Experiments"])
        try await putState(as: .maya, in: room, type: "m.room.join_rules", content: ["join_rule": "public"])
        try await setDisplayName(of: .maya, in: room)
        for person in [CorpusPerson.ben, .priya] {
            let member = try await peer(person)
            try await member.sync()
            try await member.join(room)
            try await setDisplayName(of: person, in: room)
        }
        try await noorAccepts(room)
        manifest.expect(.room(room, named: "Glass Experiments"), for: .glassExperiments)
        manifest.expect(.unencrypted(room), for: .glassExperiments)
        manifest.made(.glassExperiments)
        return CorpusText.glassExperiments.map { CorpusStep(row: .glassExperiments, room: room, line: $0, kind: .message(.stored)) } + [glassPreviewStep()]
    }

    // MARK: People and worlds

    /// `person`'s peer, registering the person on their world (with a password, for the scripted login) and uploading
    /// device and one-time keys on first use, and with `senders` cross-signed, the person's identity signing the device.
    func peer(_ person: CorpusPerson) async throws -> InProcessPeer {
        if let known = peers[person] {
            return known
        }
        let world = try self.world(of: person)
        let account = try world.routes.register(person.localpart, password: person.password, displayName: person.displayName)
        givePhoto(to: person, on: world, as: account)
        let made = try InProcessPeer(connection: world.server, account: account)
        try await made.uploadKeys(oneTimeKeys: Self.oneTimeKeys)
        if senders != .identityless, !publishedByTheirRow.contains(person) {
            try await made.publishCrossSigning()
        }
        peers[person] = made
        accounts[person] = account
        manifest.people[person] = account.userId
        return made
    }

    /// Models completed verifications in the ordinary transcript renders. Each recorded identity is the current pin
    /// from the peer's published keys. The rows that exercise verification run their own flows.
    private func recordCheckedPeerIdentities() async throws {
        let account = session.surface.key
        guard let process = scene.composition.process, let owner = await process.runtime.coordinator.runtime(of: account) else {
            throw CorpusFailure.fabric("Noor's account was not running")
        }
        let users = accounts.values.map(\.userId).sorted { $0.rawValue < $1.rawValue }
        let context = process.environment.attention.context(receivedAt: scene.time.timeSource.continuousNow)
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            for user in users {
                guard case .interned(let nid) = try txn.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: txn),
                    pin.state == .pinned
                else {
                    continue
                }
                try IdentityPins.adoptVerified(user, master: pin.masterKey, in: &txn)
            }
        }
    }

    /// The world `person` lives on.
    func world(of person: CorpusPerson) throws -> DesignWorld {
        guard let world = scene.worlds.world(named: person.server) else {
            throw CorpusFailure.world("no world \(person.server)")
        }
        return world
    }

    /// `person`'s user ID.
    func user(_ person: CorpusPerson) throws -> UserId {
        try UserId(person.userID)
    }

    /// Sends one raw request of `person`'s first device to their world and fails unless it succeeded.
    func call(_ person: CorpusPerson, _ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue) async throws {
        guard let account = accounts[person] else {
            throw CorpusFailure.world("\(person) has no account")
        }
        let request = ServerRequest(method, "/_matrix/client/v3/" + path, body: .bytes(body.encoded()), caller: .bearer(account.accessToken))
        let server = try world(of: person).server
        let reply = await server.exchange(request)
        guard case .answered(let answer) = reply, (200..<300).contains(answer.status) else {
            throw CorpusFailure.world("\(method) \(path): \(reply)")
        }
    }

    /// Writes a state event as `person`.
    func putState(as person: CorpusPerson, in room: RoomId, type: String, stateKey: String = "", content: JSONValue) async throws {
        try await call(person, .put, "rooms/\(Self.segment(room.rawValue))/state/\(type)/\(Self.segment(stateKey))", body: content)
    }

    /// Sets `person`'s display name (and photo, for the photographed) in `room`, as a client's profile change writes
    /// it into each joined room.
    func setDisplayName(of person: CorpusPerson, in room: RoomId) async throws {
        var content: JSONObject = ["membership": "join", "displayname": .string(person.displayName)]
        if let avatar = avatars[person] {
            content["avatar_url"] = .string(avatar)
        }
        try await putState(as: person, in: room, type: "m.room.member", stateKey: person.userID, content: .object(content))
    }

    /// A read receipt of `person` on `event`.
    func receipt(of person: CorpusPerson, reading event: EventId, in room: RoomId) async throws {
        try await call(person, .post, "rooms/\(Self.segment(room.rawValue))/receipt/m.read/\(Self.segment(event.rawValue))", body: [:])
    }

    /// `person`'s peer syncs (so it knows every joined device) and sends `text` into `room`; the event's ID.
    func peerSends(_ text: String, from person: CorpusPerson, in room: RoomId) async throws -> EventId {
        let sender = try await peer(person)
        try await sender.sync()
        return try await sender.send(text: text, in: room)
    }

    /// `person`'s peer syncs and sends an event of `type` with `content` into `room`, encrypted where the room is;
    /// the event's ID.
    func peerSends(_ content: JSONValue, type: String, from person: CorpusPerson, in room: RoomId) async throws -> EventId {
        let sender = try await peer(person)
        try await sender.sync()
        return try await sender.send(content, type: type, in: room)
    }

    /// `person`'s second device (Priya's laptop, rows 4 and 15), a peer of its own with its device and one-time keys on
    /// the world, made on first use.
    func secondDevice(of person: CorpusPerson) async throws -> InProcessPeer {
        if let known = secondDevices[person] {
            return known
        }
        let world = try world(of: person)
        let device = try world.model.addDevice(for: try account(person))
        let made = try InProcessPeer(connection: world.server, account: device)
        try await made.uploadKeys(oneTimeKeys: Self.oneTimeKeys)
        secondDevices[person] = made
        secondAccounts[person] = device
        return made
    }

    /// The account of `person`'s second device, once `secondDevice(of:)` made it.
    func secondDeviceAccount(of person: CorpusPerson) throws -> ModelAccount {
        guard let device = secondAccounts[person] else {
            throw CorpusFailure.world("\(person) has no second device")
        }
        return device
    }

    /// A path segment, percent-encoded.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }

    // MARK: Fabric's own actions

    /// Noor accepts the invite to `room` through the window's room actions, and the corpus settles until her join is on
    /// the world; in a room where she is `named`, her room profile follows.
    func noorAccepts(_ room: RoomId, named: Bool = true) async throws {
        let model = scene.worlds.org.model
        let noor = try user(.noor)
        let readers = session.surface.readers
        let facts = RoomFacts(account: noor)
        try await scene.settle("the invite to \(room.rawValue) in Noor's store") {
            (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                if case .known(.invited) = try facts.ownMembership(of: room, in: snapshot) { true } else { false }
            }.value) ?? false
        }
        try await session.actions.accept(room)
        try await scene.settle("Noor's join of \(room.rawValue)") { model.membership(of: noor, in: room) == "join" }
        if named {
            try await setDisplayName(of: .noor, in: room)
        }
    }

    /// Noor sends `text` into `room` through her account's send path, as the composer submits it, and the corpus settles
    /// until the world holds it; the event's ID.
    func noorSends(_ text: String, in room: RoomId) async throws -> EventId {
        let model = scene.worlds.org.model
        let noor = CorpusPerson.noor.userID
        let before = model.timeline(of: room).filter { $0.sender == noor }.count
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: ["msgtype": "m.text", "body": .string(text)],
            kind: .message, target: .none, thread: .main)
        _ = try await session.surface.sends.submit(send, origin: .ui)
        try await scene.settle("Noor's message in \(room.rawValue)") { model.timeline(of: room).filter { $0.sender == noor }.count > before }
        guard let event = model.timeline(of: room).last(where: { $0.sender == noor }), let id = try? EventId(event.eventId) else {
            throw CorpusFailure.world("Noor's message in \(room.rawValue)")
        }
        return id
    }

    /// Noor sends an event of `type` with `content` into `room` through her account's send path, as the composer or the
    /// menus submit it (`kind`, `target` and `thread` as they set them), and the corpus settles until the world holds it;
    /// the event's ID.
    func noorSends(
        _ content: JSONObject, type: String, kind: OutgoingKind, target: SendTarget, thread: SendThread, in room: RoomId
    ) async throws -> EventId {
        let model = scene.worlds.org.model
        let noor = CorpusPerson.noor.userID
        let before = model.timeline(of: room).count { $0.sender == noor }
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType(type), content: content, kind: kind, target: target, thread: thread)
        _ = try await session.surface.sends.submit(send, origin: .ui)
        try await scene.settle("Noor's \(type) in \(room.rawValue)") { model.timeline(of: room).count { $0.sender == noor } > before }
        guard let event = model.timeline(of: room).last(where: { $0.sender == noor }), let id = try? EventId(event.eventId) else {
            throw CorpusFailure.world("Noor's \(type) in \(room.rawValue)")
        }
        return id
    }

    /// Lists `room` as Noor's direct chat with `person` in `m.direct`, through the account's shared-document edit.
    func markDirect(_ room: RoomId, with person: CorpusPerson) async throws {
        try await markDirect(room, withUser: try user(person))
    }

    /// Lists `room` as Noor's direct chat with `user` in `m.direct`, through the account's shared-document edit.
    func markDirect(_ room: RoomId, withUser user: UserId) async throws {
        let keyed = try KeyedDocumentEdit(.direct(.add(user, room)))
        _ = try await session.surface.commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
    }

    /// Chooses the key-sharing policy that also shares with people who publish no cross-signing identity
    /// (`crossSignedOrIdentityless`, EI 1.18) through the setting's own command: the corpus's peers never cross-sign,
    /// and under the default (`crossSignedOnly`, owner decision 15) Fabric would withhold every room key from them.
    func shareKeysWithPeopleWithoutCrossSigning() async throws {
        let change = SharingPolicyCommand(.account(.crossSignedOrIdentityless))
        _ = try await session.surface.commands.submit(try Command(change, lane: .independent, origin: .ui))
        let readers = session.surface.readers
        try await scene.settle("the key-sharing policy for people without cross-signing") {
            (try? await readers.read { snapshot throws(StoreFailure) in
                try SharingPolicyStore.account(in: snapshot) == .chosen(.crossSignedOrIdentityless)
            }.value) ?? false
        }
    }

    // MARK: Time

    /// Moves the scene's clock to `instant` (from the worlds' epoch) and lets the composition come to rest; an instant
    /// before the clock's reading fails, since the corpus's history only moves forward. A move ends with the worlds'
    /// quiet answer to Fabric's parked long polls (`DesignScene.answerParkedLongPolls()`): the worlds skip the empty
    /// answers a quiet server gives every 30 s, so Fabric's first-byte deadlines pass during the move and its coordinator
    /// counts the server unreachable until an answer comes.
    func at(_ instant: Duration) async throws {
        let now = scene.time.continuous.now.offset
        guard instant >= now else {
            throw CorpusFailure.world("the corpus moved back in time to \(instant) from \(now); the clock's last moves: \(scene.moves.suffix(12))")
        }
        let gap = instant - now
        guard gap > .zero else {
            return
        }
        if gap > Self.awakeGap {
            await scene.sleepMachine(for: gap - Self.awakeGap)
            await scene.advance(by: Self.awakeGap)
        } else {
            await scene.advance(by: gap)
        }
        await scene.answerParkedLongPolls()
    }

    /// The longest gap between two corpus events the Mac spends awake: a longer one (a lunch break, a night) is spent
    /// asleep but for its last minutes, as a laptop between conversations is, so the awake-time timers of two days
    /// (the store's five-minute safety passes) do not all run between two messages.
    static let awakeGap = Duration.seconds(600)

    /// The one-time keys each peer publishes: Fabric's one device claims one per peer device, and the fallback key
    /// covers any further claim, so more would only cost key generation per scene.
    static let oneTimeKeys = 2
}

/// The corpus's instants, as distances from the worlds' epoch, Monday 2026-10-26 09:00 UTC (DESIGN.md 5.2).
enum CorpusTime {
    /// Monday at `hour`:`minute` UTC.
    static func monday(hour: Int, minute: Int, second: Int = 0) -> Duration {
        .seconds((hour - 9) * 3_600 + minute * 60 + second)
    }

    /// Tuesday at `hour`:`minute` UTC.
    static func tuesday(hour: Int, minute: Int, second: Int = 0) -> Duration {
        .seconds(86_400) + monday(hour: hour, minute: minute, second: second)
    }

    /// Wednesday at `hour`:`minute` UTC.
    static func wednesday(hour: Int, minute: Int, second: Int = 0) -> Duration {
        .seconds(172_800) + monday(hour: hour, minute: minute, second: second)
    }

    /// The renders' "now": Wednesday 2026-10-28 10:00 UTC.
    static let now = wednesday(hour: 10, minute: 0)
}

/// A part of the corpus one scene seeds: a whole row, or one of Design Review's three parts (row 4), so a scene seeds
/// only what its checks read and stays within the design test's time (`docs/TESTING.md` 1.6).
enum CorpusPart: Hashable, Sendable, CustomStringConvertible {
    /// A whole row; row 4 with all three of its parts.
    case row(CorpusRow)
    /// One part of row 4, with the room and its conversation it builds on.
    case designReview(DesignReviewPart)

    /// `row 7 community`, or `row 4 designReview: files`.
    var description: String {
        switch self {
        case .row(let row): row.description
        case .designReview(let part): "\(CorpusRow.designReview): \(part)"
        }
    }
}

/// Row 4's parts: the room with its conversation; the thread, reactions, edits, replies, mentions, the location, the pins
/// and Priya's second device (`designReviewRelationSteps`); the photos, files and Ben's image (`designReviewFileSteps`).
enum DesignReviewPart: Int, Sendable, CaseIterable, Comparable, CustomStringConvertible {
    /// The room, its members and its conversation.
    case conversation
    /// The relations and kinds, on the conversation.
    case relations
    /// The photos and files.
    case files

    /// Parts compare in table order.
    static func < (lhs: DesignReviewPart, rhs: DesignReviewPart) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The part's name.
    var description: String {
        switch self {
        case .conversation: "conversation"
        case .relations: "relations"
        case .files: "files"
        }
    }
}

/// What a scene seeds once the parts it asked for are expanded with what they build on: the rows whose steps run, and
/// which of Design Review's parts.
struct CorpusSelection: Equatable {
    /// The rows whose steps run (row 4 for any of its parts: its room and conversation).
    let rows: Set<CorpusRow>
    /// Design Review's parts.
    let designReview: Set<DesignReviewPart>

    /// The selection of `asked` and, transitively, what each builds on (`DesignCorpus.requirements(of:)`).
    init(_ asked: [CorpusPart]) {
        var rows: Set<CorpusRow> = []
        var parts: Set<DesignReviewPart> = []
        var pending = asked
        while let next = pending.popLast() {
            switch next {
            case .row(let row):
                if row == .designReview {
                    parts.formUnion(DesignReviewPart.allCases)
                }
                guard rows.insert(row).inserted else {
                    continue
                }
                pending += DesignCorpus.requirements(of: row)
            case .designReview(let part):
                rows.insert(.designReview)
                parts.insert(part)
                parts.insert(.conversation)
            }
        }
        self.rows = rows
        designReview = parts
    }
}

/// One event of the corpus's replay: a row's message or receipt in its room, or an action of its own.
struct CorpusStep {
    /// The row it belongs to.
    let row: CorpusRow
    /// The room of a message or a receipt; an action finds its own.
    let room: RoomId?
    /// Who, when and what.
    let line: CorpusLine
    /// A message, a read receipt on Noor's latest message, or an action.
    let kind: CorpusStepKind

    /// The step's room; a message or a receipt without one fails.
    func inRoom() throws -> RoomId {
        guard let room else {
            throw CorpusFailure.missingRoom("the room of \(row)'s step at \(line.at)")
        }
        return room
    }
}

/// What a corpus step does.
enum CorpusStepKind {
    /// Sends the line's text; a peer's message records `expectation`.
    case message(CorpusStepExpectation)
    /// The line's sender reads Noor's latest message in the room.
    case receipt
    /// Runs a step of its own at the line's instant: a room made, a relation sent, a state written.
    case action(@MainActor () async throws -> Void)
}

/// What Fabric's store must show of a peer's message.
enum CorpusStepExpectation {
    /// Decrypted by Fabric's device.
    case decrypted
    /// Stored (an unencrypted room).
    case stored
    /// Nothing beyond the row's other expectations.
    case none
}

/// One line of a corpus conversation: who sends it, when, its text, and the key later steps find its event under.
struct CorpusLine {
    /// The sender.
    let from: CorpusPerson
    /// When, from the worlds' epoch.
    let at: Duration
    /// The text.
    let text: String
    /// The key of `DesignCorpus.events` the sent event is kept under, when a later step refers to it.
    let key: String?

    /// A line from its parts.
    init(from: CorpusPerson, at: Duration, text: String, key: String? = nil) {
        self.from = from
        self.at = at
        self.text = text
        self.key = key
    }
}

/// The corpus's conversations, in the cast's own words (DESIGN.md 5.2, principle 19).
enum CorpusText {
    /// Row 2: twenty messages with Alice over two days, in runs, with runs 4 min 59 s and 5 min 1 s apart where [D46]'s
    /// grouping needs both sides.
    static let aliceConversation: [CorpusLine] = [
        CorpusLine(from: .alice, at: CorpusTime.monday(hour: 9, minute: 5), text: "Morning! Did the new build reach you?"),
        CorpusLine(from: .alice, at: CorpusTime.monday(hour: 9, minute: 6), text: "It should have the card shadows we talked about."),
        CorpusLine(from: .noor, at: CorpusTime.monday(hour: 9, minute: 12), text: "Got it, installing now."),
        CorpusLine(from: .noor, at: CorpusTime.monday(hour: 9, minute: 13), text: "The sidebar looks much calmer."),
        CorpusLine(from: .alice, at: CorpusTime.monday(hour: 9, minute: 17, second: 59), text: "Great. Tell me if the list feels too dense."),
        CorpusLine(from: .alice, at: CorpusTime.monday(hour: 9, minute: 23, second: 0), text: "Also, the search field moved to the centre."),
        CorpusLine(from: .noor, at: CorpusTime.monday(hour: 11, minute: 40), text: "Density is fine at medium."),
        CorpusLine(from: .alice, at: CorpusTime.monday(hour: 14, minute: 2), text: "Lunch tomorrow?"),
        CorpusLine(from: .noor, at: CorpusTime.monday(hour: 14, minute: 3), text: "Yes, the usual place at noon."),
        CorpusLine(from: .alice, at: CorpusTime.tuesday(hour: 9, minute: 30), text: "Running five minutes late."),
        CorpusLine(from: .noor, at: CorpusTime.tuesday(hour: 9, minute: 31), text: "No rush."),
        CorpusLine(from: .alice, at: CorpusTime.tuesday(hour: 13, minute: 15), text: "Thanks for lunch!"),
        CorpusLine(from: .alice, at: CorpusTime.tuesday(hour: 13, minute: 16), text: "I wrote up the notes from the review."),
        CorpusLine(from: .noor, at: CorpusTime.tuesday(hour: 16, minute: 45), text: "Read them, they look right to me."),
        CorpusLine(from: .alice, at: CorpusTime.wednesday(hour: 8, minute: 55), text: "Can you check the dark mode cards today?"),
        CorpusLine(from: .alice, at: CorpusTime.wednesday(hour: 8, minute: 56), text: "The rim might be too strong."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 20), text: "Looking at it after standup."),
        CorpusLine(from: .alice, at: CorpusTime.wednesday(hour: 9, minute: 25), text: "Perfect."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 38), text: "It is a little strong. I will lower it."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 39), text: "See you tomorrow then"),
    ]

    /// Row 4: Design Review's conversation, Tuesday and Wednesday.
    static let designReview: [CorpusLine] = [
        CorpusLine(from: .ava, at: CorpusTime.tuesday(hour: 10, minute: 30), text: "Welcome to Design Review. Shell feedback goes here."),
        CorpusLine(from: .ben, at: CorpusTime.tuesday(hour: 11, minute: 2), text: "The toolbar items line up with the cards now.", key: "ben-toolbar"),
        CorpusLine(from: .maya, at: CorpusTime.tuesday(hour: 11, minute: 4), text: "Agreed, and the gutters read well at 980 points.", key: "maya-gutters"),
        CorpusLine(from: .ava, at: CorpusTime.wednesday(hour: 9, minute: 10), text: "@Noor Haddad can you check the header capsules?", key: "ava-mention"),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 14), text: "On it."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 15), text: "The Find button needs one more point of padding.", key: "noor-padding"),
        CorpusLine(from: .chloe, at: CorpusTime.wednesday(hour: 9, minute: 40), text: "Spec link: https://example.org/design/header"),
        CorpusLine(from: .ben, at: CorpusTime.wednesday(hour: 9, minute: 53), text: "Pushed the padding fix."),
    ]

    /// Row 6: Glass Experiments, Wednesday morning.
    static let glassExperiments: [CorpusLine] = [
        CorpusLine(from: .maya, at: CorpusTime.wednesday(hour: 8, minute: 40), text: "Trying clear glass on the jump pills."),
        CorpusLine(from: .ben, at: CorpusTime.wednesday(hour: 8, minute: 44), text: "Regular glass reads better over photos."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 8, minute: 50), text: "Keep regular glass for now."),
    ]
}

/// What a corpus holds once it seeded (`DesignCorpus.snapshot()`), kept by a template for its clones.
struct CorpusSnapshot: Sendable {
    /// What was seeded.
    let manifest: CorpusManifest
    /// Whether the cast publish cross-signing identities.
    let senders: CorpusSenders
    /// The people whose identity their own row publishes.
    let publishedByTheirRow: Set<CorpusPerson>
    /// The peers, by person, on the template's worlds.
    let peers: [CorpusPerson: InProcessPeer]
    /// Each person's first device.
    let accounts: [CorpusPerson: ModelAccount]
    /// Noor's latest message in each room.
    let lastOfNoor: [RoomId: EventId]
    /// The second devices, on the template's worlds.
    let secondDevices: [CorpusPerson: InProcessPeer]
    /// The accounts of the second devices.
    let secondAccounts: [CorpusPerson: ModelAccount]
    /// The events later steps refer to.
    let events: [String: EventId]
    /// The 60 members of row 7.
    let members: [Int: ModelAccount]
    /// The photographed people's photos.
    let avatars: [CorpusPerson: String]
    /// The seed of the next file's attachment key.
    let fileSeed: UInt64
    /// The sticker pack's image URIs.
    let stickers: [String]
    /// The server's notices account.
    let noticesAccount: ModelAccount?
    /// The parts the seeding left out.
    let skipped: Set<RowPart>
}

/// How the corpus's people establish their identities.
enum CorpusSenders: Hashable, Sendable {
    /// Each person publishes an identity that signs their device.
    case crossSigned
    /// Each person cross-signs their device, and Noor already checked the pinned identities.
    case verified
    /// No one publishes one: every message from them draws the authenticity warning of an identityless device.
    case identityless
}
