import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Document keys are a function of the message alone (the store author's reading of the switch's rule "a moved store
/// answers exactly as a store written live"): messages of one millisecond sort by their tie, not by the order they
/// arrived in, so a file the move rebuilds orders them as the live file does.
@Suite(.scratchDirectory)
struct SearchFileKeyTests {
    /// The room.
    static let room = TestIDs.room("keys")

    /// The same messages, eight of one millisecond and two of others, written in one order in one transaction and in
    /// the reverse order one transaction each, get the same key each. Fails if the tie depends on arrival (the
    /// deliberate mistake: the lowest free tie of the millisecond).
    @Test func keysDoNotDependOnArrivalOrder() async throws {
        // Arrange
        let sameMillisecond = (0..<8).map { TestEvent.text("same-ms-\($0)", "message \($0)", at: 1_700_000_000_000) }
        let others = [TestEvent.text("earlier", "earlier", at: 1_699_999_999_999), TestEvent.text("later", "later", at: 1_700_000_000_001)]
        let events = sameMillisecond + others
        let live = try await SearchFileHarness.make(named: "keys-live")
        let moved = try await SearchFileHarness.make(named: "keys-moved")

        // Act
        try await live.receive(events, in: Self.room)
        for event in events.reversed() {
            try await moved.receive([event], in: Self.room)
        }

        // Assert
        let liveKeys = Dictionary(uniqueKeysWithValues: try await live.records().map { ($0.event, $0.key) })
        let movedKeys = Dictionary(uniqueKeysWithValues: try await moved.records().map { ($0.event, $0.key) })
        #expect(liveKeys.count == 10)
        #expect(liveKeys == movedKeys)
        #expect(Set(sameMillisecond.compactMap { liveKeys[$0.id.rawValue] }.map { $0 >> 16 }) == [1_700_000_000_000])
        await live.close()
        await moved.close()
    }
}
