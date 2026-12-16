import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Flattening of `m.receipt` content (spec `receipts.md`; DC 6.4 "Receipts").
struct ReceiptEntryTests {
    /// Every (event, type, user) entry becomes one item; threads, timestamps and unknown types are kept and a
    /// malformed entry does not affect its neighbours.
    @Test func receiptContentFlattensIntoIsolatedEntries() throws {
        let content = try EventContentView(
            try JSONFixture.view(
                #"{"$e1":{"m.read":{"@a:fabric.test":{"ts":10,"thread_id":"main"},"@b:fabric.test":{"thread_id":"$root"},"bad":{}},"org.example.receipt":{"@c:fabric.test":{}}},"notanevent":{"m.read":{}}}"#))

        let entries = ReceiptEntry.entries(of: content)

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

    /// The flattened entries and `ReceiptContent` name every receipt type of one event alike, including
    /// `m.fully_read`, which only one of two separate enums used to know.
    @Test func entriesAndReceiptContentNameTypesAlike() throws {
        let text = #"{"$e1":{"m.read":{"@a:fabric.test":{}},"m.read.private":{"@a:fabric.test":{}},"m.fully_read":{"@a:fabric.test":{}},"org.example.receipt":{"@a:fabric.test":{}}}}"#
        let content = try EventContentView(try JSONFixture.view(text))

        let entryTypes = ReceiptEntry.entries(of: content).compactMap { $0.validValue?.type }
        let contentTypes = try ReceiptContent(json: try JSONFixture.view(text)).events.flatMap { $0.receipts.map(\.type) }

        #expect(entryTypes == [.read, .readPrivate, .fullyRead, .unknown("org.example.receipt")])
        #expect(entryTypes == contentTypes)
    }
}
