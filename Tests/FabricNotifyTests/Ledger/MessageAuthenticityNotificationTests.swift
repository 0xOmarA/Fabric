import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
@testable import FabricNotify
import FabricProtocol
import FabricStore
import FabricStringsBase
import FabricSync
import FabricTestScratchTesting
import Testing

/// The authenticity exceptions of a message notification (PN 1.7.10, CR-W7-22; spec `end_to_end_encryption.md` lines
/// 81 to 91; owner decision 16, answer 5): a message whose session another user's device created carries the warning
/// naming that user above its preview, a message from a device its owner has not cross-signed is never previewed, every
/// other authenticity keeps the preview, a late decryption takes the exception, and a posted notification keeps it when
/// trust changes later. A live message that reads `notCrossSigned` while its sender's device list waits for a query is
/// held for the list (PN 1.7.6), bounded by the context grace.
@Suite(.scratchDirectory)
struct MessageAuthenticityNotificationTests {
    /// The claimed sender.
    static let carol = try! UserId("@carol:example.org")
    /// The bridge whose device created the session.
    static let bridge = try! UserId("@bridge:example.org")
    /// The room.
    static let room = try! RoomId("!bridged:example.org")
    /// The decrypted text.
    static let secret: JSONValue = ["msgtype": "m.text", "body": "secret plans"]

    /// A message from another user's session warns and names the session's owner: above the preview at privacy `full`,
    /// alone at `senderOnly`; `hidden` stays "New activity".
    @Test(arguments: [
        (NotificationPrivacy.full, "via @bridge:example.org: secret plans"), (.senderOnly, "via @bridge:example.org: hidden"), (.hidden, "activity"),
    ])
    func bridgedMessageNotificationShowsTheWarning(privacy: NotificationPrivacy, expected: String) async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: privacy)

        // Act
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .otherUsersDevice(Self.bridge), content: Self.secret)
        let shown = try await fixture.shownText()

        // Assert
        #expect(shown == expected)
        await fixture.release()
    }

    /// A message from a device its owner has not cross-signed is a sentence naming the sender, with no preview of any
    /// kind, at `full` and at `senderOnly`; the rendered body holds nothing of the message.
    @Test(arguments: [NotificationPrivacy.full, .senderOnly])
    func unverifiedDeviceNotificationWithholdsTheText(privacy: NotificationPrivacy) async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: privacy)
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))

        // Act
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        let shown = try await fixture.shownText()
        let text = try #require(try await fixture.shownRequest()?.text)
        let body = renderer.render(text).body

        // Assert
        #expect(shown == "unverified device")
        #expect(body.contains("sent a message from an unverified device"))
        #expect(body.contains(Self.carol.rawValue))
        #expect(!body.contains("secret"))
        await fixture.release()
    }

    /// A clear message after the room's encryption event (`ClearArrival`) says "Not encrypted" above its preview at
    /// privacy `full` and alone at `senderOnly`, and the rendered body starts with the words; `hidden` stays "New
    /// activity". The same message in a room not known encrypted is an ordinary message.
    @Test(arguments: [
        (NotificationPrivacy.full, "not encrypted: wire it now"), (.senderOnly, "not encrypted: hidden"), (.hidden, "activity"),
    ])
    func clearMessageInAnEncryptedRoomSaysItIsNotEncrypted(privacy: NotificationPrivacy, expected: String) async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: privacy)
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let encryption = TestEvent(
            id: try EventId("$encryption"), sender: Self.carol, type: "m.room.encryption", stateKey: "", content: ["algorithm": "m.megolm.v1.aes-sha2"],
            age: 1_000, unsigned: [])
        try await fixture.sync(Self.room, [encryption], origin: LedgerOrigins.live())
        try await fixture.encrypt(Self.room, by: try EventId("$encryption"))

        // Act
        try await fixture.sync(Self.room, [.text("$clear", from: Self.carol, "wire it now")], origin: LedgerOrigins.live())
        let shown = try await fixture.shownText()
        let body = try await fixture.shownRequest().map { renderer.render($0.text).body } ?? ""

        // Assert
        #expect(shown == expected)
        if privacy != .hidden {
            #expect(body.hasPrefix(L10n.notificationNotEncrypted()), "\(body)")
        }
        await fixture.release()
    }

    /// In a room not known encrypted a clear message is an ordinary message.
    @Test func clearMessageInAnUnencryptedRoomIsAnOrdinaryMessage() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)

        // Act
        try await fixture.sync(Self.room, [.text("$clear", from: Self.carol, "wire it now")], origin: LedgerOrigins.live())
        let shown = try await fixture.shownText()

        // Assert
        #expect(shown == "message: wire it now")
        await fixture.release()
    }

    /// Every other authenticity, `identitylessDevice` included (EI 1.23's split), keeps PN 1.7.10's preview.
    @Test(arguments: try Self.otherAuthenticities())
    func otherAuthenticityValuesKeepThePreview(authenticity: MessageAuthenticity) async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)

        // Act
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: authenticity, content: Self.secret)
        let shown = try await fixture.shownText()

        // Assert
        #expect(shown == "message: secret plans")
        await fixture.release()
    }

    /// A placeholder shown after the decryption grace takes the warning in its silent update when the message decrypts
    /// with another user's session.
    @Test func lateDecryptedMessageTakesItsAuthenticityRow() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        try await fixture.sync(Self.room, [.encrypted("$e1", from: Self.carol)], origin: LedgerOrigins.live())
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let placeholder = try await fixture.shownText()
        let nid = try #require(try await fixture.eventNid(try EventId("$e1")))
        fixture.authenticity.set(nid, .otherUsersDevice(Self.bridge))

        // Act
        try await fixture.decrypt(Self.room, try EventId("$e1"), type: "m.room.message", content: Self.secret)
        let updated = try await fixture.shownText()

        // Assert
        #expect(placeholder == "new message")
        #expect(updated == "via @bridge:example.org: secret plans")
        await fixture.release()
    }

    /// A notification posted for a device its owner had not cross-signed keeps withholding the message after that
    /// device becomes trusted: an edit's update is built on the posted row, so the text never appears.
    @Test func notificationKeepsItsAuthenticityRowWhenTrustChanges() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        let posted = try await fixture.shownText()
        let original = try #require(try await fixture.eventNid(try EventId("$e1")))
        fixture.authenticity.set(original, .verified)

        // Act
        try await fixture.placeEncryptedEdit("$edit", of: "$e1", in: Self.room, from: Self.carol, authenticity: .verified, body: "new plans")
        let after = try await fixture.shownText()

        // Assert
        #expect(posted == "unverified device")
        #expect(after == "unverified device")
        await fixture.release()
    }

    /// A message that reads `notCrossSigned` while carol's device list waits for a query is held, not posted with the
    /// sentence. A trust change of another user leaves it held even once carol's list is settled; the change of carol's
    /// trust inputs posts it with the authenticity her list gives, as its only notification.
    @Test func unverifiedVerdictWaitsForTheSenderDeviceList() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        let event = try EventId("$e1")
        let held = try await fixture.candidate(Self.room, event)?.state
        let whileHeld = try await fixture.shownText()
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)
        try await fixture.trustChanged(of: Self.bridge, touching: event)
        let afterOtherUser = try await fixture.candidate(Self.room, event)?.state

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let shown = try await fixture.shownText()
        let messages = try await fixture.presented().filter { $0.row.lane == .messages }

        // Assert
        #expect(held == .awaitingContext)
        #expect(whileHeld == "none")
        #expect(afterOtherUser == .awaitingContext)
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "message: secret plans")
        #expect(messages.count == 1)
        await fixture.release()
    }

    /// A trust change of carol's while her list still waits for a query keeps the message held; when the context grace
    /// expires without the list, it is posted with the sentence, the strict reading.
    @Test func heldMessageTakesTheSentenceWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        let event = try EventId("$e1")
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let stillHeld = try await fixture.candidate(Self.room, event)?.state
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }

        // Act
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let shown = try await fixture.shownText()

        // Assert
        #expect(stillHeld == .awaitingContext)
        #expect(graces.count == 1)
        guard case .contextGrace? = graces.first else {
            Issue.record("the held message has no context grace: \(graces)")
            return
        }
        #expect(shown == "unverified device")
        await fixture.release()
    }

    /// A live mention held for carol's device list keeps its own sound when the context grace expires: it is posted
    /// with the sentence and the mention rule's sound, as a live arrival the owner saw, not as a released catch-up grant.
    @Test func heldLiveMentionKeepsItsSoundWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let mention: JSONValue = ["msgtype": "m.text", "body": "are you there?", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: mention)
        let event = try EventId("$e1")
        let held = try await fixture.candidate(Self.room, event)?.state
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }

        // Act
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let present = try await fixture.presentedNotification(of: event)

        // Assert
        #expect(held == .awaitingContext)
        #expect(try await fixture.shownText() == "unverified device")
        #expect(present?.request?.sound == .standard)
        await fixture.release()
    }

    /// A decrypted MatrixRTC notification from carol while her device list waits for a query is not held: it never
    /// carries the sentence, so it is posted at once as an `unsupportedCall` notification (PN 1.9).
    @Test func callNotificationFromASenderWithAPendingListIsPostedAtOnce() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        try await fixture.sync(Self.room, [.encrypted("$call", from: Self.carol)], origin: LedgerOrigins.live())
        let event = try EventId("$call")
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)

        // Act
        try await fixture.decrypt(
            Self.room, event, type: "m.rtc.notification",
            content: ["notification_type": "ring", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]])
        let state = try await fixture.candidate(Self.room, event)?.state
        let present = try await fixture.presented().first { row in
            guard case .unsupportedCall? = row.request?.text else {
                return false
            }
            return true
        }

        // Assert
        #expect(state == .shown(.individual))
        #expect(present != nil)
        await fixture.release()
    }

    /// An encrypted edit from another user's session adds the warning to the update of a message whose original came
    /// from the sender's own device.
    @Test func bridgedEditAddsTheWarningToTheUpdate() async throws {
        // Arrange
        let fixture = try await Self.prepared(privacy: .full)
        try await fixture.deliverEncrypted("$e1", in: Self.room, from: Self.carol, authenticity: .verified, content: Self.secret)
        let posted = try await fixture.shownText()

        // Act
        try await fixture.placeEncryptedEdit(
            "$edit", of: "$e1", in: Self.room, from: Self.carol, authenticity: .otherUsersDevice(Self.bridge), body: "new plans")
        let after = try await fixture.shownText()

        // Assert
        #expect(posted == "message: secret plans")
        #expect(after == "via @bridge:example.org: new plans")
        await fixture.release()
    }

    /// A fixture with `privacy` and the room of carol and another member.
    static func prepared(privacy: NotificationPrivacy) async throws -> LedgerFixture {
        let fixture = try await LedgerFixture.make()
        try await fixture.setPrivacy(privacy)
        try await fixture.createRoom(room, members: [carol, try UserId("@dave:example.org")])
        return fixture
    }

    /// The seven authenticity values that keep the preview.
    static func otherAuthenticities() throws -> [MessageAuthenticity] {
        let secrets = try OlmAccountSecrets.generate()
        return [
            .verified, .crossSignedUnverifiedUser, .identitylessDevice, .unauthenticatedSource(.backup(try BackupVersion("1"))),
            .sharedByInviter(try UserId("@inviter:example.org")),
            .deletedDevice(.device(try DeviceId("GONE"), curve25519: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)),
            .senderIdentityChanged,
        ]
    }
}

/// The encrypted messages and notification texts of the authenticity tests.
extension LedgerFixture {
    /// Places encrypted `id` from `sender` live, then decrypts it to `content` with `authenticity`.
    func deliverEncrypted(_ id: String, in room: RoomId, from sender: UserId, authenticity value: MessageAuthenticity, content: JSONValue) async throws {
        try await sync(room, [.encrypted(id, from: sender)], origin: LedgerOrigins.live())
        let event = try EventId(id)
        guard let nid = try await eventNid(event) else {
            throw LedgerFixtureError.missingEvent
        }
        authenticity.set(nid, value)
        try await decrypt(room, event, type: "m.room.message", content: content)
    }

    /// Places an encrypted edit `id` of `original`, already decrypted to `body` with `authenticity` as EI decrypts it in
    /// the placing transaction.
    func placeEncryptedEdit(
        _ id: String, of original: String, in room: RoomId, from sender: UserId, authenticity value: MessageAuthenticity, body: String
    ) async throws {
        let event = try EventId(id)
        let relation: JSONValue = ["rel_type": "m.replace", "event_id": .string(original)]
        let nid = try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.intern(event, receivedIn: try txn.intern(room)).nid
        }
        plaintext.decrypt(
            nid, type: "m.room.message",
            content: ["msgtype": "m.text", "body": .string("* " + body), "m.new_content": ["msgtype": "m.text", "body": .string(body)], "m.relates_to": relation])
        authenticity.set(nid, value)
        let envelope: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "S", "device_id": "D", "m.relates_to": relation,
        ]
        try await sync(room, [.event(id, from: sender, type: "m.room.encrypted", content: envelope)], origin: LedgerOrigins.live())
    }

    /// Marks `trust` for `user` as EI does when it applies their device list, in a transaction that touches `event`'s
    /// row and nothing a room input reads.
    func trustChanged(of user: UserId, touching event: EventId) async throws {
        guard let nid = try await eventNid(event) else {
            throw LedgerFixtureError.missingEvent
        }
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestEventWrite.touch, nid, effect: .changes([.trust: [.user(user)]]))
        }
    }

    /// Records `room` encrypted by its stored event `event`, as the state writer does when it applies it.
    func encrypt(_ room: RoomId, by event: EventId) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event), case .interned(let nid) = try txn.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the encryption event is not stored"))
            }
            let settings = EncryptionSettings(content: RoomEncryptionContent(algorithm: .megolmV1), event: reference.nid)
            try RoomEncryptionStore.observe(.validEvent(settings), evidence: .streamStateEvent, room: room, nid: nid, in: &txn)
        }
    }

    /// The live message-lane notification's request.
    func shownRequest() async throws -> PresentationRequest? {
        try await presented().last { $0.row.lane == .messages && ($0.row.state == .pending || $0.row.state == .delivered) }?.request
    }

    /// The live notification's text in short: its authenticity exception and preview.
    func shownText() async throws -> String {
        guard let text = try await shownRequest()?.text else {
            return "none"
        }
        return switch text {
        case .message(_, _, let preview): "message: " + Self.describe(preview)
        case .messageViaOtherUsersDevice(_, _, let owner, let preview): "via \(owner.user.rawValue): " + Self.describe(preview)
        case .messageFromUnverifiedDevice: "unverified device"
        case .messageNotEncrypted(_, _, let preview): "not encrypted: " + Self.describe(preview)
        case .newMessage: "new message"
        case .activity: "activity"
        case .invite, .incomingCall, .callWaiting, .missedCall, .unsupportedCall, .summary, .verificationRequest, .responseNotSent, .quarantinedActivity:
            "other"
        }
    }

    /// A preview in short.
    static func describe(_ preview: MessagePreview) -> String {
        switch preview {
        case .text(let text): text.revealForDisplay()
        case .hidden: "hidden"
        case .emote, .media, .file, .poll: "other"
        }
    }
}

/// Why a fixture helper could not go on.
enum LedgerFixtureError: Error {
    /// The event was not stored.
    case missingEvent
}
