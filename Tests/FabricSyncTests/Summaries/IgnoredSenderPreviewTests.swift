import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The room-list preview of a room whose newest message comes from a user the account ignores (DC 9.9, 10.3;
/// `ignore_users.md`: "The client should either hide previous content sent by the newly ignored user or perform a new
/// /sync"): an ignored user's message is no latest-event candidate, the `m.ignored_user_list` write itself finds every
/// affected room's pointer again in its own commit, and lifting the ignore finds the user's message again. The writes
/// are the production apply (`GlobalAccountData.write`) into a store with the production projections; each read
/// follows exactly one commit, and the audit compares the incremental pointer with a rebuild from primary data.
@Suite(.scratchDirectory)
struct IgnoredSenderPreviewTests {
    /// The user the account ignores.
    static let spam = UserID.make("@spam:example.org")
    /// A third user, whom the ignored user invites.
    static let carol = UserID.make("@carol:example.org")

    /// The newest message is Spam's: ignoring Spam moves the preview back to Bob's message in the commit that wrote the
    /// list, and lifting the ignore brings Spam's message back, both equal to a rebuild.
    @Test func ignoringTheNewestSenderMovesThePreviewBackAndUnignoringRestoresIt() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("ignored")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room) + [try Self.member(Self.spam, "join", in: room)])
        try await fixture.deliver([.message("b1", "from bob", sender: SummaryFixture.bob), .message("s1", "from spam", sender: Self.spam)], in: room)
        let before = try await fixture.summary(room)

        // Act
        try await Self.setIgnoreList(in: fixture, content: Self.list([Self.spam]))
        let ignored = try await fixture.summary(room)
        let ignoredAudit = try await fixture.audit([room])
        try await Self.setIgnoreList(in: fixture, content: Self.list([]))
        let restored = try await fixture.summary(room)
        let restoredAudit = try await fixture.audit([room])

        // Assert
        #expect(before?.latest == .event(EventID.make("s1")))
        #expect(ignored?.latest == .event(EventID.make("b1")))
        #expect(ignored?.preview == .text(UserText("from bob")))
        #expect(ignoredAudit.isEmpty, "\(ignoredAudit)")
        #expect(restored?.latest == .event(EventID.make("s1")))
        #expect(restored?.preview == .text(UserText("from spam")))
        #expect(restoredAudit.isEmpty, "\(restoredAudit)")
    }

    /// Spam sent the newest message and then left: the preview still shows it, ignoring Spam moves it back to Bob's
    /// message, and lifting the ignore finds Spam's message again although Spam is no longer joined.
    @Test func aSenderWhoLeftIsFoundAgainWhenTheIgnoreIsLifted() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("left")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room) + [try Self.member(Self.spam, "join", in: room)])
        try await fixture.deliver([.message("b1", "from bob", sender: SummaryFixture.bob), .message("s1", "from spam", sender: Self.spam)], in: room)
        try await fixture.state(room, [try Self.member(Self.spam, "leave", in: room, id: "$spam-left")])
        let before = try await fixture.summary(room)

        // Act
        try await Self.setIgnoreList(in: fixture, content: Self.list([Self.spam]))
        let ignored = try await fixture.summary(room)
        try await Self.setIgnoreList(in: fixture, content: Self.list([]))
        let restored = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(before?.latest == .event(EventID.make("s1")))
        #expect(ignored?.latest == .event(EventID.make("b1")))
        #expect(restored?.latest == .event(EventID.make("s1")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// A sender whose member event the store does not hold (lazy loading sends members only for the timeline's senders,
    /// and not every server does) is still taken out of the preview it holds: the ignore write marks the room because its
    /// stored preview is that user's event.
    @Test func aSenderWithoutAMemberEventIsTakenOutOfThePreview() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("ghost")
        let ghost = UserID.make("@ghost:example.org")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("b1", "from bob", sender: SummaryFixture.bob), .message("g1", "from ghost", sender: ghost)], in: room)
        let before = try await fixture.summary(room)

        // Act
        try await Self.setIgnoreList(in: fixture, content: Self.list([ghost]))
        let ignored = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(before?.latest == .event(EventID.make("g1")))
        #expect(ignored?.latest == .event(EventID.make("b1")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// An ignored user's state candidate still qualifies (the specification keeps state events visible): the invite Spam
    /// sends is the room's latest event while a message Spam sends after it is not.
    @Test func anIgnoredUsersInviteStillQualifiesWhileTheirMessageDoesNot() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("invite")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room) + [try Self.member(Self.spam, "join", in: room)])
        try await Self.setIgnoreList(in: fixture, content: Self.list([Self.spam]))
        let invite = TestEvent(
            "inv", type: "m.room.member", sender: Self.spam, timestamp: 1_100, stateKey: Self.carol.rawValue, content: ["membership": "invite"])

        // Act
        try await fixture.deliver([.message("b1", "from bob", sender: SummaryFixture.bob), invite], in: room)
        let afterInvite = try await fixture.summary(room)
        try await fixture.deliver([.message("s2", "from spam", sender: Self.spam, timestamp: 1_200)], in: room)
        let afterMessage = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(afterInvite?.latest == .event(EventID.make("inv")))
        #expect(afterMessage?.latest == .event(EventID.make("inv")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// One catch-up segment of 20 messages per room across 12 rooms, while the account ignores Spam, leaves every room
    /// previewing its newest message; in every other room Spam sends a 21st message, which is no candidate, so those
    /// rooms too stay at "catch-up 19", and the audit finds such a room's incremental pointer equal to a rebuild. This is
    /// the functional clause of the wall-clock `SummaryBudgetTests` with the ignore list read in the candidacy
    /// (scripts/coverage-suspended.txt); its 100 rooms become 12, as in `SegmentPreviewTests`, because each room's
    /// preview is decided on its own, so the count of rooms changes nothing the test checks, while 100 rooms of 20
    /// messages take over a second in a debug build.
    @Test func aManyRoomCatchUpLeavesEveryRoomAtItsNewestShownMessage() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = (0..<12).map { RoomID.make("segment\($0)") }
        for room in rooms {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await Self.setIgnoreList(in: fixture, content: Self.list([Self.spam]))
        let segment = rooms.enumerated().map { index, room in
            let catchUp: [TestEvent] = (0..<20).map { .message("m\($0)r\(index)", "catch-up \($0)", timestamp: 3_000 + Int64($0)) }
            let ignored: [TestEvent] = index.isMultiple(of: 2) ? [] : [.message("spam\(index)", "from spam", sender: Self.spam, timestamp: 3_100)]
            return SegmentRoom(room: room, events: catchUp + ignored)
        }

        // Act
        try await fixture.deliver(segment: segment)
        let previews = try await fixture.read { snapshot throws(StoreFailure) in
            var previews: [SummaryPreview?] = []
            for room in rooms {
                guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                    previews.append(nil)
                    continue
                }
                previews.append(summary.preview)
            }
            return previews
        }
        let audit = try await fixture.audit([rooms[1]])

        // Assert
        #expect(previews == Array(repeating: .text(UserText("catch-up 19")), count: 12))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// The store lists exactly the users of the last synced `m.ignored_user_list`, sorted by user ID, and answers for one
    /// user: a later list without Alice lists only Bob, and a user the store never saw is not ignored.
    @Test func ignoredUsersListReadsTheSyncedAccountData() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let stranger = UserID.make("@stranger:example.org")
        try await Self.setIgnoreList(in: fixture, content: Self.list([SummaryFixture.bob, SummaryFixture.alice]))

        // Act
        let both = try await fixture.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.list(in: snapshot) }
        try await Self.setIgnoreList(in: fixture, content: Self.list([SummaryFixture.bob]))
        let answers = try await fixture.read { snapshot throws(StoreFailure) in
            IgnoreAnswers(
                list: try IgnoredUsersReading.list(in: snapshot), alice: try IgnoredUsersReading.contains(SummaryFixture.alice, in: snapshot),
                bob: try IgnoredUsersReading.contains(SummaryFixture.bob, in: snapshot), stranger: try IgnoredUsersReading.contains(stranger, in: snapshot))
        }

        // Assert
        #expect(both == [SummaryFixture.alice, SummaryFixture.bob])
        #expect(answers == IgnoreAnswers(list: [SummaryFixture.bob], alice: false, bob: true, stranger: false))
    }

    /// Writes the account's `m.ignored_user_list` with `content` as a sync head segment does (`GlobalAccountData.write`),
    /// with `sync.refreshRoomState` and `sync.unignoreRefetch` registered, which an unignore queues for the joined rooms the
    /// user is joined to.
    static func setIgnoreList(in fixture: SummaryFixture, content: String) async throws {
        let steps = StateSnapshotSteps(
            sender: MemoryDocumentServer(), account: fixture.schema.store.account, readers: fixture.readers, paths: fixture.schema.store.paths,
            ingest: RoomStateIngest(account: SummaryFixture.me))
        var kinds = IntentKindRegistry()
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(
            UnignoreRefetchKind(
                sender: MemoryDocumentServer(), account: fixture.schema.store.account, writer: fixture.writer,
                settlement: FetchedEventSettlement(account: SummaryFixture.me, payloads: NoStoredPayloads()), time: ManualTimeSource().timeSource))
        try kinds.register(UnignoreMembershipKind(sender: MemoryDocumentServer(), account: fixture.schema.store.account, kinds: kinds, time: ManualTimeSource().timeSource,
                versions: AdvertisedVersions.unknown))
        let creator = IntentCreator(kinds: kinds)
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(Array(#"{"type":"m.ignored_user_list","content":\#(content)}"#.utf8)).root)
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: creator, trace: TraceID.random(), in: &txn)
        }
    }

    /// The content of an `m.ignored_user_list` ignoring `users`.
    static func list(_ users: [UserId]) -> String {
        #"{"ignored_users":{\#(users.map { #""\#($0.rawValue)":{}"# }.joined(separator: ","))}}"#
    }

    /// `user`'s member event of `room` stating `membership`.
    static func member(_ user: UserId, _ membership: String, in room: RoomId, id: String? = nil) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(
            "m.room.member", user.rawValue, #"{"membership":"\#(membership)"}"#, id: id ?? "$member-\(user.rawValue)", sender: user.rawValue, in: room)
    }
}

/// The ignore-list reads of one snapshot.
struct IgnoreAnswers: Sendable, Equatable {
    /// `IgnoredUsersReading.list`.
    let list: [UserId]
    /// Whether Alice is ignored.
    let alice: Bool
    /// Whether Bob is ignored.
    let bob: Bool
    /// Whether a user the store never saw is ignored.
    let stranger: Bool
}
