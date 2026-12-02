import FabricCore
@testable import FabricNotify
import FabricRichText
import FabricStore
import FabricTestScratchTesting
import Testing

/// An arriving notification cannot enter a previously frozen bulk command even when it matches the same view.
@Suite(.scratchDirectory)
struct ActivityBulkTriageTests {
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
