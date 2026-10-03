import FabricCore
import FabricStore
import Foundation
import Testing

/// The quarantine tables of backbone 3.2 and 2.7.
struct QuarantineTests {
    /// A room that faults on every batch keeps one `quarantine` row and at most one `quarantine_item` per key.
    @Test func quarantineRowsAreBoundedByKeys() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let scope = DirtyScope.room(try RoomId("!faulty:example.org"))
        let keys = ["receipt:m.read:main", "account_data:m.fully_read", "stripped:m.room.member"].map(QuarantineItemKey.init)

        // Act
        for delta in 1...30 {
            _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
                try txn.recordQuarantinedDelta(
                    scope, failure: delta == 1 ? .constraint(ConstraintName(kind: .unique, detail: "first")) : .busy,
                    raw: .plain(Array("delta \(delta)".utf8)))
                try txn.upsertQuarantineItem(scope, key: keys[delta % 3], raw: .sealed(Array("item \(delta)".utf8)))
            }
        }
        let state = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: scope) }
        let items = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in try txn.quarantineItems(of: scope)
        }

        // Assert
        guard case .quarantined(let record) = state.value else {
            Issue.record("the room is not quarantined")
            return
        }
        #expect(record.deltas == 30)
        #expect(record.failure == "constraint")
        #expect(record.firstCommit == (try CommitSeq(1)))
        #expect(record.lastCommit == (try CommitSeq(30)))
        #expect(items.value.map(\.key.rawValue) == ["account_data:m.fully_read", "receipt:m.read:main", "stripped:m.room.member"])
        #expect(items.value.map { String(decoding: $0.raw, as: UTF8.self) } == ["item 28", "item 30", "item 29"])
    }

    @Test func successfulRepairClearsTheScopeAndKeepsOtherRooms() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let repaired = DirtyScope.room(try RoomId("!repaired:example.org"))
        let other = DirtyScope.room(try RoomId("!other:example.org"))
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            for scope in [repaired, other] {
                try txn.recordQuarantinedDelta(scope, failure: .busy, raw: .plain([1]))
                try txn.upsertQuarantineItem(scope, key: QuarantineItemKey("receipt"), raw: .plain([2]))
            }
        }

        // Act
        let record = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in try txn.clearQuarantine(repaired)
        }.record
        let counts = try await fixture.readers().read { snapshot throws(StoreFailure) in
            [try snapshot.quarantineItemCount(of: repaired), try snapshot.quarantineItemCount(of: other)]
        }

        // Assert
        #expect(counts.value == [0, 1])
        #expect(record.changes.scopes(of: .health) == [repaired])
        #expect(try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: repaired) }.value == .clear)
    }
}
