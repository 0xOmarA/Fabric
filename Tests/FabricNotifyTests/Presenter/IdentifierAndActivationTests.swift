import FabricCore
import FabricNotify
import FabricStore
import FabricWork
import Testing

/// PN-T12: notification identifiers (every kind, with generations, and the health prefix) and activation URLs
/// encode and decode, carry no Matrix identifier, and an account prefix matches exactly that account's identifiers
/// (PN 1.7.10, 1.8.7).
struct IdentifierAndActivationTests {
    /// Two accounts.
    static let accounts = [try! AccountKey("0123456789abcdef0123456789abcdef"), try! AccountKey("0123456789abcdef0123456789abcde0")]
    /// Two store tags.
    static let tags = [try! StoreTag("a1b2c3d4"), try! StoreTag("00000000")]
    /// A room.
    static let room = try! RoomNid(7)
    /// An event.
    static let event = try! EventNid(42)

    /// One subject of each kind, generations included.
    static let subjects: [NotificationSubject] = [
        .event(room: room, event: event), .invite(room: room, membershipEpoch: 3), .ring(room: room, invite: event),
        .missedCall(room: room, invite: event), .summary(room: room, generation: 5), .summary(room: room, generation: 6),
        .alert(.verificationRequest, digest: AlertKeyDigest(of: .verificationFlow("flow")), generation: 1),
        .alert(.responseNotSent, digest: AlertKeyDigest(of: .intent(IntentID.random())), generation: 2),
        .alert(.quarantinedActivity, digest: AlertKeyDigest(of: .room(room)), generation: 3),
    ]

    /// One destination of each kind.
    static let destinations: [ActivationDestination] = [
        .notification(NotificationDestination(account: accounts[0], target: .account)),
        .notification(NotificationDestination(account: accounts[0], target: .room(room))),
        .notification(NotificationDestination(account: accounts[0], target: .event(room: room, event: event, threadRoot: nil))),
        .notification(NotificationDestination(account: accounts[1], target: .event(room: room, event: event, threadRoot: try! EventNid(40)))),
        .notification(NotificationDestination(account: accounts[0], target: .call(room: room, invite: event))),
        .notification(NotificationDestination(account: accounts[0], target: .callBack(room: room))),
        .callAction(NotificationDestination(account: accounts[0], target: .call(room: room, invite: event)), .answer),
        .callAction(NotificationDestination(account: accounts[1], target: .callBack(room: room)), .callBack),
        .notification(NotificationDestination(account: accounts[0], target: .verification(AlertKeyDigest(of: .verificationFlow("flow"))))),
        .healthFix(.agent), .healthFix(.account(accounts[1])),
    ]

    /// A ring's Answer and a missed call's Call Back carry what the button does in their URL, apart from the clicks on the
    /// same notifications, which only open: each has its own text.
    @Test func callButtonsHaveTheirOwnUrls() {
        // Arrange
        let ring = NotificationDestination(account: Self.accounts[0], target: .call(room: Self.room, invite: Self.event))
        let missed = NotificationDestination(account: Self.accounts[0], target: .callBack(room: Self.room))

        // Act
        let texts = [
            ActivationURL(.notification(ring)), ActivationURL(.callAction(ring, .answer)), ActivationURL(.notification(missed)),
            ActivationURL(.callAction(missed, .callBack)),
        ].map(\.text)

        // Assert
        #expect(
            texts == [
                "x-fabric-open://n?v=1&k=call&a=0123456789abcdef0123456789abcdef&r=7&e=42",
                "x-fabric-open://n?v=1&k=answer&a=0123456789abcdef0123456789abcdef&r=7&e=42",
                "x-fabric-open://n?v=1&k=callBack&a=0123456789abcdef0123456789abcdef&r=7",
                "x-fabric-open://n?v=1&k=callBack&a=0123456789abcdef0123456789abcdef&r=7&x=1",
            ])
    }

    /// Every identifier and URL decodes to what it encodes, health identifiers name their scope and never an
    /// account's subject, no text carries a Matrix sigil or server name, and each account's prefix selects exactly
    /// its own identifiers in both store tags.
    @Test func identifiersAndActivationUrlsRoundTrip() throws {
        // Arrange
        var identifiers: [NotificationIdentifier] = []
        for account in Self.accounts {
            for tag in Self.tags {
                identifiers += try Self.subjects.map { subject throws in try NotificationIdentifier.ledger(account: account, storeTag: tag, subject: subject) }
            }
        }
        let health = [try NotificationIdentifier.health(.agent), try NotificationIdentifier.health(.account(Self.accounts[0]))]

        // Act
        let parsed = try identifiers.map { identifier throws in try identifier.parts }
        let scopes = try health.map { identifier throws in try identifier.healthScope }
        let urls = Self.destinations.map { ActivationURL($0).text }
        let decoded = try urls.map { text throws in try ActivationURL(parsing: text).destination }
        let selected = Self.accounts.map { account in identifiers.filter { $0.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(account)) } }

        // Assert
        #expect(parsed.map(\.subject) == Array(repeating: Self.subjects, count: 4).flatMap { $0 })
        #expect(parsed.map(\.storeTag) == [Self.tags[0], Self.tags[1], Self.tags[0], Self.tags[1]].flatMap { Array(repeating: $0, count: Self.subjects.count) })
        #expect(Set(identifiers).count == identifiers.count)
        #expect(scopes == [.agent, .account(Self.accounts[0])])
        #expect(health.allSatisfy { (try? $0.parts) == nil && $0.isHealthNotice })
        #expect(!identifiers.contains { $0.isHealthNotice })
        #expect(decoded == Self.destinations)
        #expect(urls.allSatisfy { $0.hasPrefix("x-fabric-open://n?v=1&k=") })
        #expect((identifiers.map(\.rawValue) + health.map(\.rawValue) + urls).allSatisfy { text in
            !text.contains("@") && !text.contains("!") && !text.contains("$") && !text.contains("#") && !text.contains("example")
        })
        #expect(selected[0].count == 2 * Self.subjects.count)
        #expect(selected[1].count == 2 * Self.subjects.count)
        #expect(Set(selected[0]).isDisjoint(with: selected[1]))
        #expect(!health.contains { $0.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(Self.accounts[0])) })
    }

    /// URLs of another version, an unknown kind, a missing, extra, repeated or reordered parameter, a nid that is not a
    /// positive integer, or a Call Back flag other than 1, are refused rather than opened somewhere.
    @Test(arguments: [
        ("x-fabric-open://n?v=2&k=room&a=0123456789abcdef0123456789abcdef&r=7", ActivationURLError.unsupportedVersion),
        ("x-fabric-open://n?v=1&k=lounge&a=0123456789abcdef0123456789abcdef&r=7", .unknownKind),
        ("x-fabric-open://n?v=1&k=room&r=7", .malformed),
        ("x-fabric-open://n?v=1&k=room&a=0123456789abcdef0123456789abcdef", .malformed),
        ("x-fabric-open://n?v=1&k=room&a=0123456789abcdef0123456789abcdef&r=7&e=42", .malformed),
        ("x-fabric-open://n?v=1&k=room&a=0123456789abcdef0123456789abcdef&r=7&r=8", .malformed),
        ("x-fabric-open://n?v=1&a=0123456789abcdef0123456789abcdef&k=room&r=7", .malformed),
        ("x-fabric-open://n?v=1&k=room&a=0123456789abcdef0123456789abcdef&r=0", .malformed),
        ("x-fabric-open://n?v=1&k=event&a=0123456789abcdef0123456789abcdef&r=7&e=-3", .malformed),
        ("x-fabric-open://n?v=1&k=room&a=@me:example.org&r=7", .malformed),
        ("https://n?v=1&k=account&a=0123456789abcdef0123456789abcdef", .malformed),
        ("x-fabric-open://n?v=1&k=answer&a=0123456789abcdef0123456789abcdef&r=7", .malformed),
        ("x-fabric-open://n?v=1&k=callBack&a=0123456789abcdef0123456789abcdef&r=7&x=2", .malformed),
        ("x-fabric-open://n?v=1&k=callBack&a=0123456789abcdef0123456789abcdef&x=1&r=7", .malformed),
    ])
    func malformedActivationUrlIsRefused(text: String, expected: ActivationURLError) {
        // Arrange
        let input = text

        // Act
        let error = #expect(throws: ActivationURLError.self) { try ActivationURL(parsing: input) }

        // Assert
        #expect(error == expected)
    }

    /// Health tags and problem codes round-trip verbatim, including a problem code this build does not know, and
    /// malformed tags are refused.
    @Test func healthTagsRoundTripVerbatim() throws {
        // Arrange
        let tags = [
            HealthNoticeTag(scope: .agent, problem: try HealthProblemCode("agentOutdated")),
            HealthNoticeTag(scope: .account(Self.accounts[0]), problem: try HealthProblemCode("someFuture.problem-v2_x")),
        ]

        // Act
        let decoded = try tags.map { tag throws in try HealthNoticeTag(encoded: tag.encoded) }
        let refused = ["agent", "agent|", "nobody|syncStalled", "agent|sync stalled", "agent|a|b"].map { (try? HealthNoticeTag(encoded: $0)) == nil }

        // Assert
        #expect(decoded == tags)
        #expect(refused == [true, true, true, true, true])
    }
}
