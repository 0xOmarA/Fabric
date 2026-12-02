import FabricCore
import FabricJSON
import FabricNotify
import FabricRichText
import FabricStore
import FabricTestScratchTesting

import Testing

@Suite(.scratchDirectory)
struct ActivityInboxTests {
    private static let release = try! RoomId("!release:example.org")
    private static let ben = try! UserId("@ben:example.org")
    private static let ava = try! UserId("@ava:example.org")

    @Test func reasonSetsAndBadgeCountOccurrences() {
        // Arrange
        var direct = ActivityPost()
        direct.conversation = .direct
        direct.addressed = .personalMention

        // Act
        let directAndMention = direct.reasons

        // Assert
        #expect(directAndMention == [.personalMention, .direct])

        var settings = ActivitySources()
        settings.directMessages = false
        #expect(directAndMention.visible(with: settings) == .personalMention)

        var followed = ActivityPost()
        followed.inThread = true
        followed.wroteRoot = true
        #expect(followed.reasons == .thread)
        #expect(ActivityBadge.unread([directAndMention, followed.reasons, .reaction], countThreads: true) == .count(2))
        #expect(ActivityBadge.unread([followed.reasons, .reaction], countThreads: false) == .dot)
        #expect(ActivityBadge.unread([.reaction], countThreads: false) == .none)

        followed.follow = .off
        followed.addressed = .personalMention
        #expect(followed.reasons == .personalMention)
        var unrelated = ActivityPost()
        unrelated.inThread = true
        unrelated.addressed = .keyword
        #expect(unrelated.reasons.isEmpty)
    }

    @Test func ordinaryRoomTrafficAndReplayDoNotInflateTheInbox() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let root = TestEvent.text("$release-root", from: LedgerFixture.me, "Plans")
        let ordinary = (0..<400).map { TestEvent.text("$ordinary-\($0)", from: Self.ben, "Routine post \($0)") }

        // Act
        try await owner.sync(Self.release, [root] + ordinary, origin: LedgerOrigins.live())
        let empty = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        // Assert
        #expect(empty.badge == .none)
        #expect(empty.groups.isEmpty)

        let mention = TestEvent.text("$addressed", from: Self.ava, "Please approve", mentions: [LedgerFixture.me])
        let thread = TestEvent.text("$followed", from: Self.ben, "Ready", thread: root.id)
        let reaction = TestEvent.event("$quiet", from: Self.ben, type: "m.reaction",
                                       content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(root.id.rawValue), "key": "👍"]])
        try await owner.sync(Self.release, [mention, thread, reaction], origin: LedgerOrigins.live(since: "one"))
        try await owner.sync(Self.release, [mention, thread, reaction], origin: LedgerOrigins.live(since: "replay"))
        let active = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(active.badge == .count(2))
        #expect(active.tabs.mentions == .count(1))
        #expect(active.tabs.threads == .count(1))
        #expect(Set(active.groups.flatMap(\.members)) == ["$addressed", "$followed", "$quiet"])
        #expect(active.groups.first { $0.members == ["$quiet"] }?.unread == 0)
        #expect(active.groups.first { $0.members == ["$followed"] }?.open == .message(Self.release, thread.id, thread: root.id))
        try await owner.receipt(Self.release, at: mention.id)
        let reduced = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(reduced.badge == .count(1))
        #expect(reduced.groups.count == 3)

        try await owner.redact(Self.release, reaction.id)
        let afterRedaction = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(Set(afterRedaction.groups.flatMap(\.members)) == ["$addressed", "$followed"])
        let reopened = try await owner.reopened()
        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivityInbox.badge(in: snapshot) } == .count(1))
        await reopened.release()
    }

    /// A named view's sealed predicate and display preferences survive reopening the account.
    @Test func savedViewsKeepOrderAndRejectStaleResurrection() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        var filter = ActivityQuery()
        filter.types = [.direct, .personalMention]
        filter.rooms = [Self.release]
        filter.unreadOnly = true
        let named = ActivitySavedView(id: "catch-up", title: UserText("Catch up"), query: filter, dense: true)
        let hidden = ActivitySavedView(id: "mentions", title: UserText("Mentions"), query: ActivityQuery(), hidden: true)

        // Act
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try named.save(in: &txn)
            try hidden.save(in: &txn)
        }
        let reopened = try await owner.reopened()
        var renamed = named
        renamed.title = UserText("Today's mentions")
        let updated = renamed
        try await reopened.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try updated.save(in: &txn)
        }

        // Assert
        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivitySavedView.read(in: snapshot) } == [updated, hidden])
        try await reopened.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivitySavedView.delete(named.id, in: &txn)
            try named.save(in: &txn)
        }
        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivitySavedView.read(in: snapshot) } == [hidden])
        await reopened.release()
    }

    /// An invitation disappears from counts and selections when the account blocks invitations.
    @Test func blockingInvitationsRetractsFeedAndBadgeTogether() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.invite(Self.release, from: Self.ben)
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        // Act
        try await owner.setGlobalAccountData("m.invite_permission_config", content: #"{"default_action":"block"}"#)
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let matching = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), in: snapshot) }
        await owner.release()

        // Assert
        #expect(before.groups.map(\.open) == [.invitation(Self.release)])
        #expect(before.badge == .count(1))
        #expect(after.badge == .none && after.groups.isEmpty && matching.isEmpty)
    }

    /// A search can reach later pages and an older matching member of a group with a newer nonmatching preview.
    @Test func retainedSearchFiltersMembersBeforeGroupingAndPagesMatchingRows() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let root = TestEvent.text("$search-thread", from: LedgerFixture.me, "Plans")
        let needle = UserText("Café handoff")
        let older = TestEvent.text("$search-older", from: Self.ben, "Café handoff", mentions: [LedgerFixture.me], thread: root.id)
        var newer = TestEvent.text("$search-newer", from: Self.ava, "An unrelated follow-up", mentions: [LedgerFixture.me], thread: root.id)
        newer.originTimestamp += 1
        let matching = (0..<53).map { TestEvent.text("$search-\($0)", from: Self.ben, "Café handoff", mentions: [LedgerFixture.me]) }
        let search: ActivitySearchPredicate = { $0.message == .text(needle) }
        try await owner.sync(Self.release, [root, older, newer] + matching, origin: LedgerOrigins.live())

        // Act
        let all = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let first = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), matching: search, in: snapshot) }
        var next = ActivityQuery()
        let boundary: ActivityCursor = try #require(first.more)
        next.after = boundary
        let nextQuery = next
        let second = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(nextQuery, matching: search, in: snapshot) }
        let selection = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: search, in: snapshot) }
        try await owner.redact(Self.release, older.id)
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: search, in: snapshot) }

        // Assert
        let members = Set(matching.map(\.id.rawValue) + [older.id.rawValue])
        #expect(all.groups.first?.preview.message == .text(UserText("An unrelated follow-up")))
        #expect(first.badge == all.badge && first.tabs == all.tabs)
        #expect(first.groups.count == 50 && first.matchingGroups == 54)
        #expect(second.groups.count == 4 && second.matchingGroups == 54 && second.more == nil)
        #expect(Set((first.groups + second.groups).flatMap(\.members)) == members)
        #expect((first.groups + second.groups).contains { $0.members == [older.id.rawValue] })
        #expect(Set(selection) == members)
        #expect(Set(after) == members.subtracting([older.id.rawValue]))
        await owner.release()
    }

    private func inbox(_ owner: LedgerFixture) -> ActivityInbox {
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        return ActivityInbox(account: LedgerFixture.account, user: LedgerFixture.me, plaintext: owner.plaintext, vocabulary: words)
    }
}
