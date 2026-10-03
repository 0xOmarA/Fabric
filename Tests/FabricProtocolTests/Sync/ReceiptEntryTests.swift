import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Flattening of `m.receipt` content (spec `receipts.md`; DC 6.4 "Receipts").
struct ReceiptEntryTests {
    /// Every (event, type, user) entry becomes one item; threads, timestamps and unknown types are kept and a
    /// malformed entry does not affect its neighbours.
    @Test func receiptContentFlattensIntoIsolatedEntries() throws {
        // Arrange
        let content = try EventContentView(
            try JSONFixture.view(
                #"{"$e1":{"m.read":{"@a:fabric.test":{"ts":10,"thread_id":"main"},"@b:fabric.test":{"thread_id":"$root"},"bad":{}},"org.example.receipt":{"@c:fabric.test":{}}},"notanevent":{"m.read":{}}}"#))

        // Act
        let entries = ReceiptEntry.entries(of: content)

        // Assert
        #expect(entries.count == 5)
        #expect(entries[0].validValue?.thread == .main)
        #expect(entries[0].validValue?.timestamp == .present(ServerInstant(milliseconds: 10)))
        #expect(entries[1].validValue?.thread == .thread(try EventId("$root")))
        #expect(entries[1].validValue?.timestamp == .absent)
        #expect(entries[2].validValue == nil)
        #expect(entries[3].validValue?.type == .unknown("org.example.receipt"))
        #expect(entries[3].validValue?.thread == .unthreaded)
        #expect(entries[4].validValue == nil)
    }
}
