import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import FabricWork
import Synchronization
import Testing

/// The production intake over a store and the production registry, on a manual clock (ES 1.6.4, 1.6.7): the caller
/// leaving or being banned ends a presented call as a hangup and sends nothing (R150), any other member event of the
/// caller leaves it presented, an invite in a public room is never presented, and an encrypted invite whose key came
/// late rings only for what its lifetime has left after the wait (R149). The intake runs as a tracked task of the scene's
/// clock and the registry's changes are recorded by another, so each wait settles the scene until the registry's next
/// change and fails when the scene comes to rest without it; nothing waits on real time.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallIntakeRulesTests {
    /// The caller's leave and a ban of the caller each reach the presented session through the intake: it ends as the
    /// caller leaving, with no hangup sent on the call's lane. The caller's hangup stored after the departure ends the
    /// call otherwise, so a departure that is not forwarded fails the test instead of leaving it waiting.
    @Test(arguments: [CallerDeparture.leave, CallerDeparture.ban])
    func counterpartLeaveAndBanReachTheSessionThroughTheIntake(_ departure: CallerDeparture) async throws {
        // Arrange
        let rig = try await IntakeRig()
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }
        try await rig.sync(.callInvite("$invite:fabric.test", call: "c1", in: rig.room, at: 1_700_000_100_000))
        let presented = await rig.scene.element(0, of: updates)

        // Act
        try await rig.sync(departure.event(in: rig.room))
        try await rig.sync(Self.hangup(in: rig.room))
        let ended = await rig.scene.element(1, of: updates)
        running.cancel()
        updates.stop()
        let outcome = await rig.registry.outcome(of: CallKey(room: rig.room, call: try CallID("c1")))

        // Assert
        #expect(presented?.phase.isIncoming == true)
        #expect(ended?.phase == .ended(.remoteHangup(.leftRoom)))
        #expect(outcome == .remoteHangup(.leftRoom))
        #expect(rig.signals.sent.isEmpty)
    }

    /// An invite that arrived in a catch-up sync (the Mac woke long after it was sent), which the system ring never
    /// rings, is not presented in-app either: the registry's first change is the live invite stored after it in another
    /// room, and it holds no session for the catch-up one.
    @Test func catchUpInviteIsNotPresented() async throws {
        // Arrange
        let other = try RoomId("!other:fabric.test")
        let rig = try await IntakeRig(others: [other])
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }

        // Act
        try await rig.scene.sync(
            [.callInvite("$old:fabric.test", call: "old", in: rig.room, at: 1_700_000_100_000)], in: rig.account, arrival: .catchUpSync, feed: rig.feed)
        try await rig.sync(.callInvite("$live:fabric.test", call: "live", in: other, at: 1_700_000_110_000))
        let first = await rig.scene.element(0, of: updates)
        running.cancel()
        updates.stop()
        let rooms = await rig.registry.sessions().map(\.call.room)

        // Assert
        #expect(first?.call == CallKey(room: other, call: try CallID("live")))
        #expect(rooms == [other])
    }

    /// An invite whose ring the notification ledger recorded as suppressed by the push rules (a muted room, an ignored
    /// sender) in the commit that stored it is not presented in-app: the registry's first change is the live invite of
    /// another room stored after it.
    @Test func inviteTheLedgerSilencedIsNotPresented() async throws {
        // Arrange
        let other = try RoomId("!other:fabric.test")
        let rig = try await IntakeRig(others: [other])
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }
        await rig.time.settle()
        try await rig.scene.sync([.callInvite("$muted:fabric.test", call: "muted", in: rig.room, at: 1_700_000_100_000)], in: rig.account)
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(SilencedRingWrite.silentByRules, NoBindings(), effect: .bookkeeping)
        }

        // Act
        try await rig.sync(.callInvite("$live:fabric.test", call: "live", in: other, at: 1_700_000_110_000))
        let first = await rig.scene.element(0, of: updates)
        running.cancel()
        updates.stop()
        let rooms = await rig.registry.sessions().map(\.call.room)

        // Assert
        #expect(first?.call == CallKey(room: other, call: try CallID("live")))
        #expect(rooms == [other])
    }

    /// A read of the intake fails (here on a row it cannot decode) and no commit follows it: a second later the intake
    /// reads again by itself, and the invite stored before the failed read is presented.
    @Test func intakeReadsAgainAfterAFailedRead() async throws {
        // Arrange
        let rig = try await IntakeRig()
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }
        await rig.time.settle()
        try await rig.scene.sync([.callInvite("$invite:fabric.test", call: "c1", in: rig.room, at: 1_700_000_100_000)], in: rig.account)
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(InviteSenderFlip.flip, NoBindings(), effect: .bookkeeping)
        }
        try await rig.sync(.text("$poke:fabric.test", in: rig.room, body: "poke", at: 1_700_000_100_500))
        await rig.time.settle()
        try await rig.scene.writeAsOwner(of: rig.account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(InviteSenderFlip.flip, NoBindings(), effect: .bookkeeping)
        }
        let beforePause = await rig.registry.sessions()

        // Act
        await rig.time.advance(by: .seconds(1))
        let presented = await rig.scene.element(0, of: updates)
        running.cancel()
        updates.stop()

        // Assert
        #expect(beforePause.isEmpty)
        #expect(presented?.call == CallKey(room: rig.room, call: try CallID("c1")))
        #expect(presented?.phase.isIncoming == true)
    }

    /// A profile change of the caller (a `join` member event) is no departure: the call stays presented, and the
    /// caller's later hangup is what ends it.
    @Test func callerProfileChangeLeavesTheCallPresented() async throws {
        // Arrange
        let rig = try await IntakeRig()
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }
        try await rig.sync(.callInvite("$invite:fabric.test", call: "c1", in: rig.room, at: 1_700_000_100_000))
        _ = await rig.scene.element(0, of: updates)

        // Act
        try await rig.sync(CallerDeparture.renamed(in: rig.room))
        try await rig.sync(Self.hangup(in: rig.room))
        let ended = await rig.scene.element(1, of: updates)
        running.cancel()
        updates.stop()

        // Assert
        #expect(ended?.phase == .ended(.remoteHangup(.hangup(.userHangup))))
        #expect(rig.signals.sent.isEmpty)
    }

    /// An invite in a room whose join rule is public reaches no session, while an invite stored after it in a private
    /// room does: the registry's first change is the private room's call, and it holds no other session.
    @Test func intakeDoesNotPresentAnInviteInAPublicRoom() async throws {
        // Arrange
        let open = try RoomId("!open:fabric.test")
        let rig = try await IntakeRig(publicRoom: open)
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }

        // Act
        try await rig.sync(.callInvite("$public:fabric.test", call: "in-public", in: open, at: 1_700_000_100_000))
        try await rig.sync(.callInvite("$private:fabric.test", call: "in-private", in: rig.room, at: 1_700_000_200_000))
        let first = await rig.scene.element(0, of: updates)
        running.cancel()
        updates.stop()
        let sessions = await rig.registry.sessions()

        // Assert
        #expect(first?.call == CallKey(room: rig.room, call: try CallID("in-private")))
        #expect(sessions.map(\.call.room) == [rig.room])
    }

    /// Alice's encrypted invite with no reported age is stored while its key is missing, and its key arrives once the
    /// manual clock moved `wait.seconds`: the intake hands the registry the wait apart from the age, so the invite rings
    /// for the 60 s an unaged invite gets less the wait. After 40 s it is presented; after 55 s, with less than the 10 s
    /// an answer needs left, it is not, and the plain invite stored after it is the registry's next change. Plain
    /// invites in two other rooms mark the reads: the first shows the intake read the encrypted one before the clock
    /// moved, the second makes it read again once the key is stored.
    @Test(arguments: [KeyWait(seconds: 40, presented: true), KeyWait(seconds: 55, presented: false)])
    func encryptedInviteRingsOnlyForTheLifetimeLeftAfterWaitingForItsKey(_ wait: KeyWait) async throws {
        // Arrange
        let sealed = try SealedInvite(call: "sealed")
        let first = try RoomId("!first:fabric.test")
        let second = try RoomId("!second:fabric.test")
        let rig = try await IntakeRig(encrypted: true, others: [first, second])
        let updates = rig.scene.record(await rig.registry.updates())
        let running = rig.scene.start("test.intake") { await rig.intake.run() }
        try await rig.sync(sealed.message(in: rig.room))
        try await rig.sync(.callInvite("$first:fabric.test", call: "first", in: first, at: 1_700_000_110_000))
        let marker = await rig.scene.element(0, of: updates)

        // Act
        await rig.time.advance(by: .seconds(wait.seconds))
        try await sealed.decrypt(in: rig)
        try await rig.sync(.callInvite("$second:fabric.test", call: "second", in: second, at: 1_700_000_120_000))
        let next = await rig.scene.element(1, of: updates)
        running.cancel()
        updates.stop()
        let rooms = await rig.registry.sessions().map(\.call.room)

        // Assert
        #expect(marker?.call == CallKey(room: first, call: try CallID("first")))
        if wait.presented {
            #expect(next?.call == CallKey(room: rig.room, call: try CallID("sealed")))
            #expect(next?.phase.isIncoming == true)
        } else {
            #expect(next?.call == CallKey(room: second, call: try CallID("second")))
            #expect(Set(rooms) == [first, second])
        }
    }

    /// Alice's hangup of call `c1`.
    private static func hangup(in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: "$hangup:fabric.test", type: "m.call.hangup",
            content: #"{"call_id":"c1","version":"1","party_id":"alicedev","reason":"user_hangup"}"#, timestamp: 1_700_000_300_000)
    }
}

/// How the caller leaves the room.
enum CallerDeparture: String, Sendable, CaseIterable {
    /// Alice leaves.
    case leave
    /// The account bans Alice.
    case ban

    /// The member event of the departure.
    func event(in room: RoomId) -> SceneMessage {
        switch self {
        case .leave:
            SceneMessage(
                room: room, id: "$leave:fabric.test", type: "m.room.member", content: #"{"membership":"leave"}"#, timestamp: 1_700_000_200_000,
                sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
        case .ban:
            SceneMessage(
                room: room, id: "$ban:fabric.test", type: "m.room.member", content: #"{"membership":"ban"}"#, timestamp: 1_700_000_200_000,
                sender: AppScene.me, stateKey: AppScene.alice.rawValue)
        }
    }

    /// Alice changing her display name.
    static func renamed(in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: "$renamed:fabric.test", type: "m.room.member", content: #"{"membership":"join","displayname":"Alice A."}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
    }
}

/// How long an encrypted invite waits for its key, and whether it is presented after that wait.
struct KeyWait: Sendable, CustomTestStringConvertible {
    /// The wait, in seconds of the manual clock.
    let seconds: Int64
    /// Whether the invite is presented once its key arrived.
    let presented: Bool

    /// The wait, for the test report.
    var testDescription: String { "\(seconds) s" }
}

/// Alice's version 1 invite for the account, encrypted with a Megolm session this device does not hold until
/// `decrypt(in:)` imports it from the key backup and decrypts the stored event, as a late key would.
struct SealedInvite: Sendable {
    /// The invite's event.
    let event: EventId
    /// The event's clear content: the ciphertext.
    let content: String
    /// The session as this device holds it once the key arrived.
    let held: MegolmInboundState
    /// Alice's identity key, which the held copy names as its creator's.
    let creatorCurve: Curve25519PublicKey
    /// Alice's signing key, which the held copy claims.
    let creatorSigning: Ed25519PublicKey

    /// The invite of `call`, encrypted for the rig's room.
    init(call: String) throws {
        event = try EventId("$sealed:fabric.test")
        let outbound = try Megolm.newOutbound()
        held = Megolm.inbound(fromOutbound: outbound)
        let secrets = try OlmAccountSecrets.generate()
        creatorCurve = secrets.identityKey.publicKey
        creatorSigning = secrets.signingKey.publicKey
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
        let invite: JSONValue = [
            "call_id": .string(call), "version": "1", "party_id": "alicedev", "lifetime": 90_000, "invitee": .string(AppScene.me.rawValue),
            "offer": ["type": "offer", "sdp": .string(sdp)],
        ]
        let payload: JSONValue = ["type": "m.call.invite", "content": invite, "room_id": .string(IntakeRig.callRoom)]
        let encrypted = try Megolm.encrypt(outbound, payload.encoded())
        let session = try FabricCore.MegolmSessionId(outbound.sessionId.value)
        let clear = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encrypted.message.base64, sessionId: session)))
        content = String(decoding: clear.jsonValue().encoded(), as: UTF8.self)
    }

    /// The stored event, with no `unsigned.age`.
    func message(in room: RoomId) -> SceneMessage {
        SceneMessage(room: room, id: event.rawValue, type: "m.room.encrypted", content: content, timestamp: 1_700_000_100_000)
    }

    /// Imports the session from the key backup and decrypts the stored invite with it, in one owner write that does not
    /// reach the intake's feed (the next sync does).
    func decrypt(in rig: IntakeRig) async throws {
        let decryption = DecryptionService(
            device: OwnDevice(user: AppScene.me, device: try DeviceId("APPROLEDEV"), account: rig.account),
            creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: AppScene.me), relevance: LedgerRelevance(),
                backup: KeyBackupStatus()))
        let room = rig.room
        let event = self.event
        let held = self.held
        let curve = creatorCurve
        let signing = creatorSigning
        let version = try BackupVersion("1")
        try await rig.scene.writeAsOwner(of: rig.account, projections: true) { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(AppScene.alice), claimedEd25519: signing)
            _ = try decryption.deliver(
                [InboundCopy(state: held, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)], in: &txn)
            guard case .interned(let stored) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the invite is not stored"))
            }
            let events = try StoredEncryptedEvents().encryptedEvents([stored.nid], in: txn).map(\.event)
            let summary = try decryption.decryptRoomEvents(events, room: room, prepared: .none, in: &txn)
            guard summary.decrypted == 1 else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the invite did not decrypt"))
            }
        }
    }
}

/// A signed-in scene with a two-member room (and optionally a public one), the production registry and intake over its
/// store on a manual clock, and a sender that records every signal.
@MainActor
struct IntakeRig {
    /// The private two-member room's ID.
    nonisolated static let callRoom = "!call:fabric.test"

    /// The scene.
    let scene: AppScene
    /// The account.
    let account: AccountKey
    /// The private two-member room.
    let room: RoomId
    /// The registry.
    let registry: CallSessionRegistry
    /// The intake.
    let intake: CallIntake
    /// The signals the registry sent.
    let signals: RecordingSignals
    /// The feed the intake follows, to which each sync publishes.
    let feed: ChangeFeed
    /// The scene's clock, which the registry and the intake run on.
    let time: ManualTimeSource

    /// The rig, with `publicRoom` joined too and its join rule public when given, the call room encrypted when
    /// `encrypted` says so, and the private two-member rooms `others` joined too.
    init(publicRoom: RoomId? = nil, encrypted: Bool = false, others: [RoomId] = []) async throws {
        scene = try AppScene()
        let signedIn = try await scene.signIn()
        account = signedIn.key
        room = try RoomId(Self.callRoom)
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        var rooms = [SceneRoom(room: room, name: "Call", state: encrypted ? [encryption] : [])]
        if let publicRoom {
            rooms.append(SceneRoom(room: publicRoom, name: "Open", state: [SceneState(type: "m.room.join_rules", content: #"{"join_rule":"public"}"#)]))
        }
        rooms += others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }
        try await scene.join(rooms, in: account)
        let readers = try scene.readers(of: account)
        time = scene.time
        signals = RecordingSignals()
        registry = CallSessionRegistry(ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: signals, iceServers: NoTurn(), time: time.timeSource)
        feed = ChangeFeed()
        intake = CallIntake(
            readers: readers, feed: feed, registry: registry, turn: nil, time: time.timeSource, start: await CallIntake.start(of: readers))
    }

    /// Stores `message` in one live sync commit published to the intake's feed.
    func sync(_ message: SceneMessage) async throws {
        try await scene.sync([message], in: account, feed: feed)
    }
}

/// Negates the sender of every stored invite, making its row one the intake cannot decode, and back.
enum InviteSenderFlip: StoreStatement {
    /// Negates `sender_nid`.
    case flip

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE event SET sender_nid = -sender_nid WHERE type = 'm.call.invite'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records the ring of every stored invite of the call room as suppressed by the push rules, as the notification ledger
/// does in the commit that stores an invite of a muted room (`notify_ring_ignored`, reason 2).
enum SilencedRingWrite: StoreStatement {
    /// Reason `silentByRules`.
    case silentByRules

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_ring_ignored (invite_nid, room_nid, reason)
        SELECT event_nid, room_nid, 2 FROM event WHERE type = 'm.call.invite'
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// A signalling path that records every signal and reports nothing.
final class RecordingSignals: CallSignalSender {
    /// The signals, in order.
    private let recorded = Mutex<[OutgoingCallSignal]>([])

    /// Nothing recorded.
    init() {}

    /// The signals sent, in order.
    var sent: [OutgoingCallSignal] {
        recorded.withLock { $0 }
    }

    /// Records the signal.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        recorded.withLock { $0.append(signal) }
    }

    /// Nothing is pending.
    func cancelPending(_ call: CallKey) async {}
}

extension CallSessionPhase {
    /// Whether the phase is a presented invite.
    var isIncoming: Bool {
        guard case .incoming = self else {
            return false
        }
        return true
    }
}
