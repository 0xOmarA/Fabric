import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricVoIP
import Foundation
import Testing

/// Notification identifiers and the sealed presentation payload (PN 1.7.10): every subject and every text case
/// round-trips, and malformed input is rejected rather than read as a default.
struct PresentationCodingTests {
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The store tag.
    static let tag = try! StoreTag("a1b2c3d4")
    /// A room.
    static let room = try! RoomNid(7)
    /// An event.
    static let event = try! EventNid(42)

    /// One subject of each kind.
    static let subjects: [NotificationSubject] = [
        .event(room: room, event: event), .invite(room: room, membershipEpoch: 3), .ring(room: room, invite: event),
        .missedCall(room: room, invite: event), .summary(room: room, generation: 5),
        .alert(.verificationRequest, digest: AlertKeyDigest(of: .verificationFlow("flow")), generation: 1),
        .alert(.responseNotSent, digest: AlertKeyDigest(of: .intent(IntentID.random())), generation: 2),
        .alert(.quarantinedActivity, digest: AlertKeyDigest(of: .room(room)), generation: 3),
    ]

    /// One text of each case, with user text that needs JSON escaping.
    static let texts: [NotificationText] = {
        let label = RoomLabel(.named(UserText("Lounge \"quoted\" \\ é")))
        let sender = SenderLabel.name(UserText("Bob\n"))
        let user = SenderLabel.userId(try! UserId("@carol:example.org"))
        return [
            .message(room: label, sender: sender, preview: .text(UserText("hello"))),
            .message(room: RoomLabel(.heroes([UserText("A"), UserText("B")], others: 2)), sender: user, preview: .emote(UserText("waves"))),
            .message(room: RoomLabel(.empty(formerMembers: [UserText("Z")])), sender: sender, preview: .media(.image)),
            .message(room: RoomLabel(.invitedBy(UserText("Dan"))), sender: sender, preview: .file(SafeFileName(received: "report.pdf")!)),
            .message(room: RoomLabel(.roomId(try! RoomId("!r:example.org"))), sender: sender, preview: .poll(UserText("Lunch?"))),
            .message(room: RoomLabel(.alias(try! RoomAlias("#lounge:example.org"))), sender: sender, preview: .hidden),
            .newMessage(room: label, sender: sender), .invite(room: label, inviter: user),
            .incomingCall(room: label, caller: sender, media: .video), .callWaiting(room: label, caller: sender, media: .voice),
            .missedCall(room: label, caller: user, media: .voice), .unsupportedCall(room: label, caller: sender),
            .summary(room: label, count: SummaryCount(messages: 12, mentions: 2, more: .unfilledGap)),
            .activity(AccountLabel(user: try! UserId("@me:example.org"))),
            .verificationRequest(account: AccountLabel(user: try! UserId("@me:example.org")), requester: .ownDevice(try! DeviceId("PHONE")), supportedMethod: true),
            .verificationRequest(account: AccountLabel(user: try! UserId("@me:example.org")), requester: .user(user), supportedMethod: false),
            .responseNotSent(room: label, reason: .interactiveAuthRequired), .quarantinedActivity(room: label),
            .messageViaOtherUsersDevice(
                room: label, sender: sender, owner: SessionOwner(label: .name(UserText("Bridge \"bot\"")), user: try! UserId("@bridge:example.org")),
                preview: .text(UserText("hello"))),
            .messageViaOtherUsersDevice(
                room: label, sender: user, owner: SessionOwner(label: .userId(try! UserId("@bridge:example.org")), user: try! UserId("@bridge:example.org")),
                preview: .hidden),
            .messageFromUnverifiedDevice(room: label, sender: sender),
        ]
    }()

    /// Every subject's identifier parses back to the account, store tag and subject it was built from, and no two
    /// subjects share an identifier.
    @Test func identifierRoundTripsEverySubject() throws {
        // Arrange
        let subjects = Self.subjects

        // Act
        let identifiers = try subjects.map { subject throws(StoreFailure) in
            try NotificationIdentifier.ledger(account: Self.account, storeTag: Self.tag, subject: subject)
        }
        let parsed = try identifiers.map { try $0.parts }

        // Assert
        #expect(parsed.map(\.subject) == subjects)
        #expect(parsed.allSatisfy { $0.account == Self.account && $0.storeTag == Self.tag })
        #expect(Set(identifiers).count == subjects.count)
        #expect(identifiers.allSatisfy { $0.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(Self.account)) })
    }

    /// Identifiers with an unknown kind, a missing field, a non-numeric subject or a health prefix do not parse.
    @Test(arguments: ["fab1.h.disk", "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.x.7.42.0", "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7",
        "fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.seven.42.0", "fab1.0123456789abcdef0123456789abcdef.A1B2C3D4.e.7.42.0"])
    func malformedIdentifierIsRejected(text: String) throws {
        // Arrange
        let identifier = try NotificationIdentifier(text)

        // Act
        let result = Result { () throws(NotificationIdentifierError) in try identifier.parts }

        // Assert
        #expect(throws: NotificationIdentifierError.malformed) { try result.get() }
    }

    /// Every text case, with every sound, interruption and relevance, encodes to the payload and decodes to the same
    /// request.
    @Test func payloadRoundTripsEveryTextCase() throws {
        // Arrange
        let identifier = try NotificationIdentifier.ledger(account: Self.account, storeTag: Self.tag, subject: .event(room: Self.room, event: Self.event))
        let requests = Self.texts.enumerated().map { index, text in
            PresentationRequest(
                identifier: identifier, group: NotificationGroup(account: Self.account, room: Self.room, threadRoot: index % 2 == 0 ? Self.event : nil),
                category: NotificationCategory.allCases[index % NotificationCategory.allCases.count], text: text,
                sound: NotificationSound.allCases[index % 3], interruption: Interruption.allCases[index % 2],
                destination: NotificationDestination(account: Self.account, target: index % 2 == 0 ? .room(Self.room) : .event(room: Self.room, event: Self.event, threadRoot: nil)),
                relevance: NotificationRelevanceScore.allCases[index % 4])
        }

        // Act
        let decoded = try requests.map { request in try PresentationRequest(json: try JSONDocument.parse(request.jsonValue().encoded()).root) }

        // Assert
        #expect(decoded == requests)
    }

    /// A payload of another format version or with an unknown text tag does not decode.
    @Test func payloadOfAnotherVersionOrUnknownTagIsRejected() throws {
        // Arrange
        let identifier = try NotificationIdentifier.ledger(account: Self.account, storeTag: Self.tag, subject: .summary(room: Self.room, generation: 1))
        let request = PresentationRequest(
            identifier: identifier, group: NotificationGroup(account: Self.account, room: Self.room, threadRoot: nil), category: .summary,
            text: Self.texts[12], sound: .none, interruption: .passive, destination: NotificationDestination(account: Self.account, target: .room(Self.room)),
            relevance: .summary)
        let text = String(decoding: request.jsonValue().encoded(), as: UTF8.self)
        let versioned = text.replacingOccurrences(of: "\"v\":1", with: "\"v\":2")
        let retagged = text.replacingOccurrences(of: "\"summary\",[", with: "\"digest\",[")

        // Act
        let original = try? PresentationRequest(json: try JSONDocument.parse(Array(text.utf8)).root)
        let otherVersion = try? PresentationRequest(json: try JSONDocument.parse(Array(versioned.utf8)).root)
        let unknownTag = try? PresentationRequest(json: try JSONDocument.parse(Array(retagged.utf8)).root)

        // Assert
        #expect(original == request)
        #expect(versioned != text)
        #expect(retagged != text)
        #expect(otherVersion == nil)
        #expect(unknownTag == nil)
    }
}
