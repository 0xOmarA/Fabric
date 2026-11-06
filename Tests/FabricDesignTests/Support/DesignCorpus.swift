import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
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
/// Rows built so far: 1 (the cast), 2 (the DM with Alice), 4 (Design Review's conversation) and 6 (Glass Experiments);
/// `builtRows` lists them, and the other rows are W14.17's remaining work.
@MainActor
final class DesignCorpus {
    /// The rows this corpus builds.
    static let builtRows: [CorpusRow] = [.cast, .aliceDirect, .designReview, .glassExperiments]

    /// The scene.
    let scene: DesignScene
    /// Noor's session.
    let session: AccountSession
    /// What was seeded.
    private(set) var manifest = CorpusManifest()
    /// The peers, by person.
    private var peers: [CorpusPerson: InProcessPeer] = [:]
    /// Each person's first device.
    private var accounts: [CorpusPerson: ModelAccount] = [:]
    /// Noor's latest message in each room, for the receipts that read it.
    private var lastOfNoor: [RoomId: EventId] = [:]

    /// A corpus over `scene`, acting as Noor through `session`.
    init(scene: DesignScene, session: AccountSession) {
        self.scene = scene
        self.session = session
        accounts[.noor] = scene.noorAccount
    }

    /// Seeds `rows` and settles until Fabric's store holds every expectation; the manifest. People are registered when
    /// a row first needs them, and row 1 registers the whole cast. Each row first makes its room on Monday morning; then every row's events are replayed
    /// in one time order, so the worlds' clock only moves forward and each event carries its own instant.
    func seed(_ rows: [CorpusRow] = DesignCorpus.builtRows) async throws -> CorpusManifest {
        try await shareKeysWithPeopleWithoutCrossSigning()
        manifest.people[.noor] = try UserId(CorpusPerson.noor.userID)
        if rows.contains(.cast) {
            try await seedCast()
        }
        var steps: [CorpusStep] = []
        for row in Self.builtRows where rows.contains(row) {
            switch row {
            case .aliceDirect: steps += try await setUpAliceDirect()
            case .designReview: steps += try await setUpDesignReview()
            case .glassExperiments: steps += try await setUpGlassExperiments()
            default: break
            }
        }
        for step in steps.sorted(by: { $0.line.at < $1.line.at }) {
            try await replay(step)
        }
        if rows.contains(.cast) {
            try expectCastNames()
        }
        try await at(CorpusTime.now)
        let session = session
        let manifest = manifest
        try await scene.settle("every seeded row in Fabric's store") {
            (try? await CorpusPresence.unmet(manifest, in: session).isEmpty) ?? false
        }
        return manifest
    }

    /// Sends one step's message at its instant (or, for a receipt, reads Noor's latest message there), recording the
    /// expectation the step asks for.
    private func replay(_ step: CorpusStep) async throws {
        try await at(step.line.at)
        switch (step.line.from, step.kind) {
        case (.noor, _):
            lastOfNoor[step.room] = try await noorSends(step.line.text, in: step.room)
        case (let person, .receipt):
            if let last = lastOfNoor[step.room] {
                try await receipt(of: person, reading: last, in: step.room)
            }
        case (let person, .message(let expectation)):
            let event = try await peerSends(step.line.text, from: person, in: step.room)
            switch expectation {
            case .decrypted: manifest.expect(.decrypted(event, in: step.room), for: step.row)
            case .stored: manifest.expect(.event(event, in: step.room), for: step.row)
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
    }

    /// Row 1's expectations, once the rooms exist: each person of Design Review under their own name there.
    private func expectCastNames() throws {
        guard let room = manifest.rooms[.designReview] else {
            return
        }
        for person in [CorpusPerson.ava, .ben, .maya, .priya, .alice, .chloe, .bob] {
            manifest.expect(.member(try user(person), named: person.displayName, in: room), for: .cast)
        }
    }

    /// Row 2: the encrypted DM with Alice Chen, 20 messages in runs over two days, Noor's last one read by Alice at 9:41.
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
        let lines = CorpusText.aliceConversation
        let messages = lines.enumerated().map { index, line in
            CorpusStep(row: .aliceDirect, room: room, line: line, kind: .message(index < 2 || index == lines.count - 1 ? .decrypted : .none))
        }
        let read = CorpusStep(row: .aliceDirect, room: room, line: CorpusLine(from: .alice, at: CorpusTime.wednesday(hour: 9, minute: 41), text: ""), kind: .receipt)
        return messages + [read]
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
        return CorpusText.glassExperiments.map { CorpusStep(row: .glassExperiments, room: room, line: $0, kind: .message(.stored)) }
    }

    // MARK: People and worlds

    /// `person`'s peer, registering the person on their world (with a password, for the scripted login) and uploading
    /// device and one-time keys on first use.
    private func peer(_ person: CorpusPerson) async throws -> InProcessPeer {
        if let known = peers[person] {
            return known
        }
        let world = try self.world(of: person)
        let account = try world.routes.register(person.localpart, password: person.password, displayName: person.displayName)
        let made = try InProcessPeer(connection: world.server, account: account)
        try await made.uploadKeys(oneTimeKeys: Self.oneTimeKeys)
        peers[person] = made
        accounts[person] = account
        manifest.people[person] = account.userId
        return made
    }

    /// The world `person` lives on.
    private func world(of person: CorpusPerson) throws -> DesignWorld {
        guard let world = scene.worlds.world(named: person.server) else {
            throw CorpusFailure.world("no world \(person.server)")
        }
        return world
    }

    /// `person`'s user ID.
    private func user(_ person: CorpusPerson) throws -> UserId {
        try UserId(person.userID)
    }

    /// Sends one raw request of `person`'s first device to their world and fails unless it succeeded.
    private func call(_ person: CorpusPerson, _ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue) async throws {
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
    private func putState(as person: CorpusPerson, in room: RoomId, type: String, stateKey: String = "", content: JSONValue) async throws {
        try await call(person, .put, "rooms/\(Self.segment(room.rawValue))/state/\(type)/\(Self.segment(stateKey))", body: content)
    }

    /// Sets `person`'s display name in `room`, as a client's profile change writes it into each joined room.
    private func setDisplayName(of person: CorpusPerson, in room: RoomId) async throws {
        try await putState(
            as: person, in: room, type: "m.room.member", stateKey: person.userID,
            content: ["membership": "join", "displayname": .string(person.displayName)])
    }

    /// A read receipt of `person` on `event`.
    private func receipt(of person: CorpusPerson, reading event: EventId, in room: RoomId) async throws {
        try await call(person, .post, "rooms/\(Self.segment(room.rawValue))/receipt/m.read/\(Self.segment(event.rawValue))", body: [:])
    }

    /// `person`'s peer syncs (so it knows every joined device) and sends `text` into `room`; the event's ID.
    private func peerSends(_ text: String, from person: CorpusPerson, in room: RoomId) async throws -> EventId {
        let sender = try await peer(person)
        try await sender.sync()
        return try await sender.send(text: text, in: room)
    }

    /// A path segment, percent-encoded.
    private static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }

    // MARK: Fabric's own actions

    /// Noor accepts the invite to `room` through the window's room actions, and the corpus settles until her join is on
    /// the world.
    private func noorAccepts(_ room: RoomId) async throws {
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
        try await setDisplayName(of: .noor, in: room)
    }

    /// Noor sends `text` into `room` through her account's send path, as the composer submits it, and the corpus settles
    /// until the world holds it; the event's ID.
    private func noorSends(_ text: String, in room: RoomId) async throws -> EventId {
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

    /// Lists `room` as Noor's direct chat with `person` in `m.direct`, through the account's shared-document edit.
    private func markDirect(_ room: RoomId, with person: CorpusPerson) async throws {
        let keyed = try KeyedDocumentEdit(.direct(.add(try user(person), room)))
        _ = try await session.surface.commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
    }

    /// Chooses the key-sharing policy that also shares with people who publish no cross-signing identity
    /// (`crossSignedOrIdentityless`, EI 1.18) through the setting's own command: the corpus's peers never cross-sign,
    /// and under the default (`crossSignedOnly`, owner decision 15) Fabric would withhold every room key from them.
    private func shareKeysWithPeopleWithoutCrossSigning() async throws {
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
    /// before the clock's reading fails, since the corpus's history only moves forward.
    private func at(_ instant: Duration) async throws {
        let now = scene.time.continuous.now.offset
        guard instant >= now else {
            throw CorpusFailure.world("the corpus moved back in time to \(instant) from \(now)")
        }
        let gap = instant - now
        if gap > Self.awakeGap {
            await scene.sleepMachine(for: gap - Self.awakeGap)
            await scene.advance(by: Self.awakeGap)
        } else if gap > .zero {
            await scene.advance(by: gap)
        }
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

/// One event of the corpus's replay: a row's message or receipt, in its room.
struct CorpusStep {
    /// The row it belongs to.
    let row: CorpusRow
    /// The room.
    let room: RoomId
    /// Who, when and what.
    let line: CorpusLine
    /// A message, or a read receipt on Noor's latest message.
    let kind: CorpusStepKind
}

/// What a corpus step does.
enum CorpusStepKind {
    /// Sends the line's text; a peer's message records `expectation`.
    case message(CorpusStepExpectation)
    /// The line's sender reads Noor's latest message in the room.
    case receipt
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

/// One line of a corpus conversation: who sends it, when, and its text.
struct CorpusLine {
    /// The sender.
    let from: CorpusPerson
    /// When, from the worlds' epoch.
    let at: Duration
    /// The text.
    let text: String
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
        CorpusLine(from: .ben, at: CorpusTime.tuesday(hour: 11, minute: 2), text: "The toolbar items line up with the cards now."),
        CorpusLine(from: .maya, at: CorpusTime.tuesday(hour: 11, minute: 4), text: "Agreed, and the gutters read well at 980 points."),
        CorpusLine(from: .priya, at: CorpusTime.tuesday(hour: 15, minute: 20), text: "Here is the inset I used:\n```\nlet inset = FabricMetric.cardGutter\n```"),
        CorpusLine(from: .ava, at: CorpusTime.wednesday(hour: 9, minute: 10), text: "@Noor Haddad can you check the header capsules?"),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 14), text: "On it."),
        CorpusLine(from: .noor, at: CorpusTime.wednesday(hour: 9, minute: 15), text: "The Find button needs one more point of padding."),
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
