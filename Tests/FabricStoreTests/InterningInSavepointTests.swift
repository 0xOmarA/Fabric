import FabricCore
@testable import FabricStore
import FabricTestScratchTesting
import Testing

/// Interning inside a large room savepoint (DC 4.1, 6.4; commit 9a522cbb4): a large join interns one user per member
/// inside the room's savepoint, after the room's own writes.
///
/// An interning insert with `RETURNING` runs as a multi-row write with a statement journal: inside a savepoint it
/// copies the pages it touches into the in-memory sub-journal and walks that journal when it ends, so every insert
/// costs the savepoint's earlier writes. The sub-journal lives in memory (`temp_store = MEMORY`), where neither the
/// VFS nor the statement counters see it, so the statement's shape is what is pinned: a single-row `VALUES` insert
/// without `RETURNING`, whose new integer is read from the connection.
@Suite(.scratchDirectory)
struct InterningInSavepointTests {
    /// Every interning insert writes one row from one `VALUES` tuple and returns nothing, so none of them needs a
    /// statement journal.
    @Test func internInsertsAreSingleRowWithoutReturning() {
        // Arrange
        let statements = InternInsertStatement.allCases

        // Act
        let texts = statements.map { "\($0.sql)".uppercased() }

        // Assert
        #expect(texts.count == 2)
        #expect(texts.allSatisfy { !$0.contains("RETURNING") }, "\(texts)")
        #expect(texts.allSatisfy { $0.hasPrefix("INSERT INTO ") && $0.hasSuffix(" VALUES (?)") }, "\(texts)")
    }

    /// Two thousand users interned inside one room savepoint that already rewrote 10,000 rows get 2,000 distinct
    /// integers, and the last one reads back as interned after the commit.
    @Test func usersInternedInsideASavepointThatRewroteTenThousandRowsGetDistinctIntegers() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh(modules: [DataCoreModule.self, ProbeModule.self])
        let writer = try await fixture.writer()
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeFill.items, Parameters(Int64(10_000), "!filler:example.org"), effect: .bookkeeping)
        }
        let room = try RoomId("!large:example.org")
        let users = try (0..<2_000).map { try UserId("@member\($0):example.org") }

        // Act
        let interned = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { inner throws(StoreFailure) -> [UserNid] in
                try inner.execute(ProbeTouchAll.items, NoBindings(), effect: .bookkeeping)
                var nids: [UserNid] = []
                for user in users {
                    nids.append(try inner.intern(user))
                }
                return nids
            }
        }.value
        let stored = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.lookup(users[1_999]) }.value

        // Assert
        #expect(Set(interned).count == 2_000)
        #expect(stored == .interned(interned[1_999]))
    }
}
