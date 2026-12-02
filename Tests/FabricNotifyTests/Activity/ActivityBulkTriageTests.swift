import FabricCore
@testable import FabricNotify
import FabricRichText
import FabricStore
import FabricTestScratchTesting
import Testing

/// An arriving notification cannot enter a previously frozen bulk command even when it matches the same view.
@Suite(.scratchDirectory)
struct ActivityBulkTriageTests {
    @Test func restoringOneClearedReplyLeavesOtherMembersReadAndANewReplyUnread() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let room = try RoomId("!activity-thread:example.org")
        let member = try UserId("@writer:example.org")
        let inbox = ActivityInbox(
            account: LedgerFixture.account, user: LedgerFixture.me, plaintext: owner.plaintext,
            vocabulary: .init(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"))
        try await owner.createRoom(room, members: [member])
        let root = TestEvent.text("$thread", from: LedgerFixture.me, "Release checklist")
        let first = TestEvent.text("$first", from: member, "Item one", thread: root.id)
        let second = TestEvent.text("$second", from: member, "Item two", thread: root.id)
        try await owner.sync(room, [root, first, second], origin: LedgerOrigins.live())
        let initial = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let group = try #require(initial.groups.first)
        let captured = Set(group.members)
        let late = TestEvent.text("$latest", from: member, "Item three", thread: root.id)
        var history = ActivityQuery()
        history.cleared = true
        let archived = history

        // Act
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.clear, ids: captured), in: &txn)
        }
        try await owner.sync(room, [late], origin: LedgerOrigins.live(since: "another-reply"))
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.restore, ids: [first.id.rawValue]), in: &txn)
        }
        let active = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let cleared = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(archived, in: snapshot) }

        // Assert
        #expect(captured == [first.id.rawValue, second.id.rawValue])
        #expect(active.groups.map(\.id) == [group.id])
        #expect(active.groups.flatMap(\.members) == [late.id.rawValue, first.id.rawValue])
        #expect(active.groups.first?.open == .message(room, late.id, thread: root.id))
        #expect(active.groups.first?.unread == 1 && active.badge == .count(1))
        #expect(cleared.groups.map(\.id) == [group.id])
        #expect(cleared.groups.flatMap(\.members) == [second.id.rawValue])
        #expect(cleared.groups.first?.unread == 0)
        await owner.release()
    }

    @Test func a4567RowClearPreservesTheNewMentionAcrossReopen() async throws {
        // Arrange
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let room = try RoomId("!activity-all:example.org")
        let member = try UserId("@writer:example.org")
        let inbox = ActivityInbox(
            account: LedgerFixture.account, user: LedgerFixture.me, plaintext: owner.plaintext,
            vocabulary: .init(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"))
        try await owner.createRoom(room, members: [member])
        for begin in stride(from: 0, to: 4567, by: 500) {
            let posts = (begin..<min(begin + 500, 4567)).map { index in
                TestEvent.text("$bulk-\(index)", from: member, "Review request \(index)", mentions: [LedgerFixture.me])
            }
            try await owner.sync(room, posts, origin: LedgerOrigins.live(since: "bulk-\(begin)"))
        }
        let selectedView = filtered()
        let page = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(selectedView, in: snapshot) }
        let late = TestEvent.text("$late-arrival", from: member, "Review this new request", mentions: [LedgerFixture.me])

        // Act
        try await owner.sync(room, [late], origin: LedgerOrigins.live(since: "late"))
        let frozen = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.freeze(selectedView, through: page.commit, in: snapshot)
        }
        let captured = Set(frozen.values.joined())
        let alreadyCleared: String = try #require(captured.first)
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.clear, ids: [alreadyCleared]), in: &txn)
        }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.clear, ids: captured), in: &txn)
        }
        let reopened = try await owner.reopened()
        let remaining = try await reopened.read { snapshot throws(StoreFailure) in try inbox.read(selectedView, in: snapshot) }
        let archiveQuery = cleared()
        let archive = try await reopened.read { snapshot throws(StoreFailure) in try inbox.read(archiveQuery, in: snapshot) }

        // Assert
        #expect(page.groups.count == 50)
        #expect(page.matchingGroups == 4567)
        #expect(page.more != nil)
        #expect(frozen.count == 4567)
        #expect(captured.count == 4567)
        #expect(!captured.contains(late.id.rawValue))
        #expect(remaining.groups.flatMap(\.members) == [late.id.rawValue])
        #expect(remaining.badge == .count(1))
        #expect(archive.matchingGroups == 4567)
        #expect(archive.groups.allSatisfy { $0.unread == 0 })
        await reopened.release()
    }

    private func filtered() -> ActivityQuery {
        var view = ActivityQuery()
        view.types = .mentions
        view.unreadOnly = true
        return view
    }

    private func cleared() -> ActivityQuery {
        var view = ActivityQuery()
        view.types = .mentions
        view.cleared = true
        return view
    }
}
