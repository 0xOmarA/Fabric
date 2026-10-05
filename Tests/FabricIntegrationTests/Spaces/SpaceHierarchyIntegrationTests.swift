import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The `/hierarchy` cache of DC 9.6 "Unjoined intermediates" against tuwunel through the real coordinator and
/// the fault proxy (`space_hierarchy.yaml`). The oracle for which rooms a space holds, and in which order, is
/// tuwunel's own answer to one raw request with a large `limit`; the cached rows are read back from the store.
@Suite(.reservedServerSlots(1), .timeLimit(.minutes(2)), .scratchDirectory)
struct SpaceHierarchyIntegrationTests {
    /// A `from` token the server refuses with `M_INVALID_PARAM` (injected by the proxy, as Synapse answers an
    /// expired token) makes `loadMore` restart from the first page: the first page is fetched again without
    /// `from`, it replaces the cache, and no second page is stored (DC 18.3 "Rooms: space graph").
    @Test func invalidHierarchyTokenRestarts() async throws {
        try await HierarchyFixture.with(suite: "hierarchy-restart", pageSize: 2) { fixture in
            // Arrange
            let alice = fixture.net.alice
            let space = try await fixture.createSpace("Restart", as: alice)
            for name in ["one", "two", "three"] {
                try await fixture.addChild(try await fixture.createRoom(name, as: alice), to: space, as: alice)
            }
            let opened = try await fixture.cache.open(space, trace: .random())
            guard case .more(let token) = opened.continuation else {
                Issue.record("the first page of four rooms in pages of two has no next_batch")
                return
            }
            let refusal = ReplacementResponse(
                status: 400, body: .json(["errcode": "M_INVALID_PARAM", "error": "Unknown pagination token"]))
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .get, path: "/hierarchy$", query: ["from": token.rawValue]), .replace(refusal, forward: .never), times: 1)
            let server = try await fixture.serverHierarchy(of: space)

            // Act
            let restarted = try await fixture.cache.loadMore(space, trace: .random())
            let stored = try await fixture.storedPages(of: space)
            let statuses = try await fixture.hierarchyStatuses()

            // Assert
            #expect(server.count == 4)
            #expect(restarted.pages.map(\.number) == [0])
            #expect(restarted.rooms.map(\.roomId) == Array(server.prefix(2)))
            #expect(stored.map(\.number) == [0])
            #expect(stored.first?.rooms == Array(server.prefix(2)))
            #expect(restarted.pages.allSatisfy { $0.fetched > opened.pages[0].fetched })
            #expect(statuses == [200, 400, 200])
        }
    }

    /// A cached page exactly 10,000 commits old is served without a request when its space is opened; one
    /// commit later it is stale, and opening the space refetches it, so a child added on the server meanwhile
    /// appears (DC 9.6: stale means older than 10,000 commits).
    @Test func pageOlderThanTenThousandCommitsIsRefetchedWhenSpaceOpens() async throws {
        try await HierarchyFixture.with(suite: "hierarchy-stale", pageSize: 10) { fixture in
            // Arrange
            let alice = fixture.net.alice
            let space = try await fixture.createSpace("Stale", as: alice)
            let first = try await fixture.createRoom("first", as: alice)
            try await fixture.addChild(first, to: space, as: alice)
            let initial = try await fixture.cache.open(space, trace: .random())
            let added = try await fixture.createRoom("added", as: alice)
            try await fixture.addChild(added, to: space, as: alice)

            // Act
            try await fixture.advanceCommits(by: 10_000)
            let atLimit = try await fixture.cache.open(space, trace: .random())
            try await fixture.advanceCommits(by: 1)
            let pastLimit = try await fixture.cache.open(space, trace: .random())
            let server = try await fixture.serverHierarchy(of: space)
            let stored = try await fixture.storedPages(of: space)
            let statuses = try await fixture.hierarchyStatuses()

            // Assert
            #expect(initial.rooms.map(\.roomId) == [space, first])
            #expect(atLimit == initial)
            #expect(pastLimit.rooms.map(\.roomId) == server)
            #expect(server.sorted() == [space, first, added].sorted())
            #expect(stored == [StoredHierarchyPage(number: 0, rooms: server, nextBatch: nil)])
            #expect(statuses == [200, 200])
        }
    }

    /// Pages fetched with each page's `next_batch` as `from` add up to tuwunel's whole hierarchy, including a
    /// subspace Alice never joined and the room below it, and each page is cached under its number with the
    /// bytes tuwunel sent; the last page has no `next_batch`.
    @Test func pagesFollowNextBatchToGrandchildThroughUnjoinedSubspace() async throws {
        try await HierarchyFixture.with(suite: "hierarchy-pages", pageSize: 2) { fixture in
            // Arrange
            let alice = fixture.net.alice
            let space = try await fixture.createSpace("Top", as: alice)
            let subspace = try await fixture.createSpace("Bob's subspace", as: fixture.bob)
            let grandchild = try await fixture.createRoom("grandchild", as: fixture.bob)
            try await fixture.addChild(grandchild, to: subspace, as: fixture.bob)
            for name in ["one", "two"] {
                try await fixture.addChild(try await fixture.createRoom(name, as: alice), to: space, as: alice)
            }
            try await fixture.addChild(subspace, to: space, as: alice)
            let server = try await fixture.serverHierarchy(of: space)

            // Act
            let pages = try await fixture.openAndLoadAll(space, limit: 10)
            let stored = try await fixture.storedPages(of: space)

            // Assert
            #expect(server.count == 5)
            #expect(server.contains(grandchild))
            #expect(server.contains(subspace))
            #expect(pages.rooms.map(\.roomId) == server)
            #expect(pages.pages.map(\.number) == [0, 1, 2])
            #expect(pages.continuation == .complete)
            #expect(stored.map(\.number) == [0, 1, 2])
            #expect(stored.flatMap(\.rooms) == server)
            #expect(stored.map { $0.nextBatch == nil } == [false, false, true])
        }
    }
}
