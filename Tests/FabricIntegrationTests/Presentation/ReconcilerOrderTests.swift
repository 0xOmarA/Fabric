import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// PN-T13: the reconciler lists the delivered notifications before it reads the store, so it never removes what
/// it posted, adds each revision once, recovers inherited rows from the delivered list, adds stale first presents
/// quietly, and learns dismissals instead of re-adding (PN 1.8.3, 1.8.4; R1-IC-04, R3-NOTIFICATIONS-04,
/// R3-NOTIFICATIONS-05).
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerOrderTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// The operating system receives titles from the account's room kind even when two rooms have misleading names.
    @Test func messageTitlesFollowTheAccountsDirectConversationList() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        let group = try RoomId("!group:example.org")
        try await fixture.createRoom(Self.room, members: [Self.bob], name: "Renamed conversation")
        try await fixture.createRoom(group, members: [Self.bob])
        let data = #"{"type":"m.direct","content":{"\#(Self.bob.rawValue)":["\#(Self.room.rawValue)"]}}"#
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(data.utf8)).root)
        try await fixture.write(try PosterFixture.liveSegment) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
        try await fixture.sync(Self.room, [.text("$direct", from: Self.bob, "direct message")])
        try await fixture.sync(group, [.text("$group", from: Self.bob, "group message")])
        let directId = try await fixture.identifier(of: try EventId("$direct"), in: Self.room)
        let groupId = try await fixture.identifier(of: try EventId("$group"), in: group)

        // Act
        let outcome = try await fixture.reconciler.pass()
        let direct = try #require(outcome.added.first { $0.identifier == directId }?.content)
        let groupNotice = try #require(outcome.added.first { $0.identifier == groupId }?.content)
        await fixture.release()

        // Assert
        let sender = "\u{2068}\(Self.bob.rawValue)\u{2069}"
        #expect(direct.title == sender && direct.subtitle == nil)
        #expect(!groupNotice.title.isEmpty && groupNotice.subtitle == sender)
    }

    /// A present and a withdraw committed between the delivered list and the store read: the new present is added
    /// once with its sound and never removed, the withdrawn notification is removed, and the next pass adds nothing.
    @Test func reconcilerReadsDeliveredBeforeStoreAndNeverRemovesWhatItPosted() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        let first = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let hold = await fixture.presenter.holdNextListing()

        // Act
        async let racing = fixture.reconciler.pass()
        await hold.reached()
        try await fixture.sync(Self.room, [.text("$m2", from: Self.bob, "second")])
        try await fixture.receipt(Self.room, at: try EventId("$m1"))
        hold.release()
        let raced = try await racing
        let second = try await fixture.identifier(of: try EventId("$m2"), in: Self.room)
        let followUp = try await fixture.reconciler.pass()
        let state = try fixture.center.state()

        // Assert
        #expect(raced.plan?.removals == [first])
        #expect(raced.added.map(\.identifier) == [second])
        #expect(followUp.added.isEmpty)
        #expect(state.adds(of: second).count == 1)
        #expect(state.adds(of: second).first?.request.sound == .standard)
        #expect(state.adds(of: second).first?.request.interruption == .active)
        #expect(state.isDelivered(second))
        #expect(!state.isDelivered(first))
        #expect(try await fixture.row(second)?.state == .delivered)
        await fixture.release()
    }

    /// A row the previous owner added but did not record is found in the delivered list by the next owner and
    /// recorded without a second add.
    @Test func inheritedPendingRowListedByTheOSIsRecordedWithoutASecondAdd() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let request = try #require(try await fixture.presented().first { $0.row.identifier == identifier }?.request)
        let renderer = NotificationTextRenderer(resolver: L10nResolverFixture.base)
        try await fixture.presenter.add(PresenterRequest(presenting: request, sound: request.sound, interruption: request.interruption, renderer: renderer))
        let next = try await fixture.reopened()

        // Act
        let outcome = try await next.reconciler.pass()
        let state = try next.center.state()

        // Assert
        #expect(outcome.added.isEmpty)
        #expect(outcome.recorded == 1)
        #expect(state.adds(of: identifier).count == 1)
        #expect(try await next.row(identifier)?.state == .delivered)
        await next.release()
    }

    /// A row the previous owner added without a record and that was edited afterwards is listed by the OS at its
    /// first revision: the next owner adds the edited revision again, quietly, rather than recording the listed
    /// identifier as that revision (CR-W7-12).
    @Test func inheritedFirstPresentListedAtALaterRevisionIsAddedAgainQuietly() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let request = try #require(try await fixture.presented().first { $0.row.identifier == identifier }?.request)
        let renderer = NotificationTextRenderer(resolver: L10nResolverFixture.base)
        try await fixture.presenter.add(PresenterRequest(presenting: request, sound: request.sound, interruption: request.interruption, renderer: renderer))
        try await fixture.sync(Self.room, [.edit("$e1", from: Self.bob, of: "$m1", "first, edited")])
        let next = try await fixture.reopened()

        // Act
        let outcome = try await next.reconciler.pass()
        let adds = try next.center.state().adds(of: identifier)

        // Assert
        #expect(outcome.added.map(\.identifier) == [identifier])
        #expect(adds.count == 2)
        #expect(adds.last?.request.content.body.contains("edited") == true)
        #expect(adds.last?.request.sound == NotificationSound.none)
        #expect(adds.last?.request.interruption == .passive)
        #expect(try await next.row(identifier)?.revision == 2)
        #expect(try await next.row(identifier)?.state == .delivered)
        await next.release()
    }

    /// A row the previous owner decided but may or may not have added, and the OS does not list, is added once,
    /// silently and passively, by the next owner.
    @Test func unknownOutcomeReaddIsSilent() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let next = try await fixture.reopened()

        // Act
        let outcome = try await next.reconciler.pass()
        let state = try next.center.state()

        // Assert
        #expect(outcome.added.map(\.identifier) == [identifier])
        #expect(state.adds(of: identifier).map(\.request.sound) == [NotificationSound.none])
        #expect(state.adds(of: identifier).map(\.request.interruption) == [.passive])
        #expect(try await next.row(identifier)?.state == .delivered)
        await next.release()
    }

    /// A first present this instance has seen pending for more than 120 s of awake time (the presenter failed
    /// meanwhile) is added passively and silently; one seen 60 s ago keeps its sound.
    @Test func rowPendingForMoreThan120sOfAwakeTimeIsAddedPassivelyAndSilently() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$old", from: Self.bob, "old")])
        await fixture.presenter.failAdds([.unavailable(.centerError)])
        try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(61))
        try await fixture.sync(Self.room, [.text("$young", from: Self.bob, "young")])
        await fixture.presenter.failAdds([.unavailable(.centerError)])
        try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(60))

        // Act
        let outcome = try await fixture.reconciler.pass()
        let old = try await fixture.identifier(of: try EventId("$old"), in: Self.room)
        let young = try await fixture.identifier(of: try EventId("$young"), in: Self.room)
        let sounds = Dictionary(uniqueKeysWithValues: outcome.added.map { ($0.identifier, $0.sound) })
        let interruptions = Dictionary(uniqueKeysWithValues: outcome.added.map { ($0.identifier, $0.interruption) })

        // Assert
        #expect(sounds[old] == NotificationSound.none)
        #expect(interruptions[old] == .passive)
        #expect(sounds[young] == .standard)
        #expect(interruptions[young] == .active)
        await fixture.release()
    }

    /// An edit of a notification the user removed is learned as a dismissal: nothing is added.
    @Test func updateOfAnUnlistedRowMarksItDismissedAndAddsNothing() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        try fixture.center.dismiss(identifier)
        try await fixture.sync(Self.room, [.edit("$e1", from: Self.bob, of: "$m1", "edited")])
        let revised = try await fixture.row(identifier)

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(revised?.state == .pending)
        #expect(revised?.revision == 2)
        #expect(outcome.added.isEmpty)
        #expect(outcome.plan?.dismissals == [identifier])
        #expect(try fixture.center.state().adds(of: identifier).count == 1)
        #expect(try await fixture.row(identifier)?.state == .dismissed)
        await fixture.release()
    }

    /// PN-S16's order at the presenter: messages decided and still pending when an invite rings (their adds
    /// unfinished, as when a batch's keys and its invite land together) are added only after the ring, which the pass
    /// gives the presenter first, with the ring sound; the messages follow in their decision order.
    @Test func pendingRingIsAddedBeforeEarlierPendingMessages() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_000_000_000))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "one"), .text("$m2", from: Self.bob, "two"), .text("$m3", from: Self.bob, "three")])
        try await fixture.sync(Self.room, [.invite("$call", from: Self.bob, call: "c1")])
        let ring = try await fixture.ringIdentifier()
        let messages = [
            try await fixture.identifier(of: try EventId("$m1"), in: Self.room), try await fixture.identifier(of: try EventId("$m2"), in: Self.room),
            try await fixture.identifier(of: try EventId("$m3"), in: Self.room),
        ]

        // Act
        let outcome = try await fixture.reconciler.pass()
        let adds = try fixture.center.state().adds

        // Assert
        #expect(outcome.added.map(\.identifier) == [ring] + messages)
        #expect(adds.map(\.request.identifier) == [ring] + messages)
        #expect(adds.first?.request.category == .ring)
        #expect(adds.first?.request.sound == .ring)
        #expect(adds.dropFirst().map(\.request.category) == [.message, .message, .message])
        #expect(adds.dropFirst().map(\.request.sound) == [.standard, NotificationSound.none, NotificationSound.none])
        await fixture.release()
    }

    /// A ring re-alert of a ring whose banner the user closed is learned as a dismissal and adds nothing.
    @Test func reAlertOfAClosedRingMarksItDismissedAndAddsNothing() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_000_000_000))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.invite("$call", from: Self.bob, call: "c1")])
        try await fixture.reconciler.pass()
        let ring = try await fixture.ringIdentifier()
        try fixture.center.dismiss(ring)
        try await fixture.reAlert(Self.room, call: "c1")

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(outcome.added.isEmpty)
        #expect(try fixture.center.state().adds(of: ring).count == 1)
        #expect(try await fixture.row(ring)?.state == .dismissed)
        await fixture.release()
    }

    /// A ring re-alert added while the ring is delivered rings again; one committed before a hangup that commits
    /// between the delivered list and the store read is never added after the withdrawal: the ring is removed.
    @Test func reAlertRacingAHangupNeverAddsAfterTheWithdrawal() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_000_000_000))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.invite("$call", from: Self.bob, call: "c1")])
        try await fixture.reconciler.pass()
        let ring = try await fixture.ringIdentifier()
        try await fixture.reAlert(Self.room, call: "c1")
        let reAlerted = try await fixture.reconciler.pass()
        try await fixture.reAlert(Self.room, call: "c1")
        let hold = await fixture.presenter.holdNextListing()

        // Act
        async let racing = fixture.reconciler.pass()
        await hold.reached()
        try await fixture.sync(Self.room, [.hangup("$hangup", from: Self.bob, call: "c1")])
        hold.release()
        let raced = try await racing
        let state = try fixture.center.state()

        // Assert
        #expect(reAlerted.added.map(\.identifier) == [ring])
        #expect(reAlerted.added.first?.sound == .ring)
        #expect(reAlerted.added.first?.interruption == .active)
        #expect(raced.plan?.removals == [ring])
        #expect(!raced.added.contains { $0.identifier == ring })
        #expect(state.adds(of: ring).count == 2)
        #expect(!state.isDelivered(ring))
        #expect(state.delivered.map(\.request.category) == [.missedCall])
        await fixture.release()
    }
}

/// Resolvers the presentation tests render with.
enum L10nResolverFixture {
    /// The base strings only.
    static var base: L10nResolver {
        L10nResolver(translations: [:])
    }
}
