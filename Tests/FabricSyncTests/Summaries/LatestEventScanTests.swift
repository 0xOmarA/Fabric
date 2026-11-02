import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The maintained latest-event pointer's bound (DC 10.3, attack R1-P5). Weaker oracle: the expected latest
/// items are the candidates the test placed, found by the rule itself.
///
/// The stores run on lowered limits, `scanBound` 4 and `fullScanChunk` 3, so a handful of reactions reach the same
/// branches DC 10.3's 200 and 500 do at hundreds; `ProductionBoundsTests` pins the production limits.
@Suite(.scratchDirectory)
struct LatestEventScanTests {
    /// The limits every store of the suite runs on.
    static let limits = Result { () throws(LatestEventLimitsError) in try LatestEventLimits(scanBound: 4, fullScanChunk: 3) }

    /// When the latest message is redacted and 7 reactions separate it from the previous message, the redacting
    /// commit reads at most 4 items and shows no latest item, and the `latestEventScan` job then finds the previous
    /// message in exactly 2 chunks of 3 items; with 3 reactions, the previous message is the 4th item and the commit
    /// finds it at once, leaving no job.
    @Test func latestEventScanIsBounded() async throws {
        // Arrange
        let far = try await Self.roomWithReactions(7)
        let near = try await Self.roomWithReactions(3)

        // Act
        try await far.fixture.deliver([.redaction("r", of: "b", sender: SummaryFixture.bob)], in: far.room)
        try await near.fixture.deliver([.redaction("r", of: "b", sender: SummaryFixture.bob)], in: near.room)
        let farAfterRedaction = try await far.fixture.summary(far.room)
        let farFullSelection = try await far.fixture.read { [plaintexts = far.fixture.plaintexts, room = far.room] snapshot throws(StoreFailure) in
            try LatestEvent.select(room: room, ownUser: SummaryFixture.me, plaintext: plaintexts, words: SummaryFixture.words, in: snapshot)
        }
        let nearAfterRedaction = try await near.fixture.summary(near.room)
        let farChunks = try await far.fixture.drainScans()
        let nearChunks = try await near.fixture.drainScans()
        let farAfterScan = try await far.fixture.summary(far.room)
        let audit = try await far.fixture.audit([far.room])

        // Assert
        #expect(farAfterRedaction?.latest == LatestItemRecord.none)
        #expect(farAfterRedaction?.preview == SummaryPreview.none)
        #expect(farFullSelection.latest == .event(EventID.make("a")))
        #expect(farFullSelection.preview == .text(UserText("first")))
        #expect(farChunks == 2)
        #expect(farAfterScan?.latest == .event(EventID.make("a")))
        #expect(farAfterScan?.preview == .text(UserText("first")))
        #expect(nearAfterRedaction?.latest == .event(EventID.make("a")))
        #expect(nearChunks == 0)
        #expect(audit.isEmpty, "\(audit)")
    }

    /// When the latest message is redacted with 6 reactions below it (beyond the bound of 4) and an undecryptable
    /// event `d` older than the previous message `a` decrypts to a message, in the same commit or while the scan job
    /// is still pending, the summary shows no latest item rather than `d` (items between the scan's last read and
    /// `d` are unread), and the scan job then finds `a` in exactly 1 chunk of 3 items, the item a rebuild selects.
    @Test(arguments: OldEventChange.allCases)
    func oldEventChangedBelowUnfinishedScanLeavesLatestToScanJob(_ change: OldEventChange) async throws {
        // Arrange
        let scan = try await Self.roomWithReactions(6, below: [LatestEventCase.encrypted("d", timestamp: 500)])
        let decryption = TestDecryption(event: EventID.make("d"), type: "m.room.message", content: ["msgtype": "m.text", "body": "old secret"])

        // Act
        try await change.apply(decryption, redacting: "b", in: scan)
        let afterChange = try await scan.fixture.summary(scan.room)
        let chunks = try await scan.fixture.drainScans()
        let afterScan = try await scan.fixture.summary(scan.room)
        let audit = try await scan.fixture.audit([scan.room])

        // Assert
        #expect(afterChange?.latest == LatestItemRecord.none, "\(change)")
        #expect(afterChange?.preview == SummaryPreview.none, "\(change)")
        #expect(chunks == 1, "\(change)")
        #expect(afterScan?.latest == .event(EventID.make("a")), "\(change)")
        #expect(afterScan?.preview == .text(UserText("first")), "\(change)")
        #expect(audit.isEmpty, "\(change): \(audit)")
    }

    /// A joined room on the suite's limits holding the `below` events, a message, `count` reactions to it, and a
    /// newer message `b`, which is the latest.
    private static func roomWithReactions(_ count: Int, below: [TestEvent] = []) async throws -> ScanRoom {
        let fixture = try await SummaryFixture.make(limits: try limits.get())
        let room = RoomID.make("scan\(count)")
        try await fixture.join(room, state: try SummaryState.room(room))
        if !below.isEmpty {
            try await fixture.deliver(below, in: room)
        }
        try await fixture.deliver([.message("a", "first", sender: SummaryFixture.bob)], in: room)
        try await fixture.deliver(
            (0..<count).map { .reaction("re\($0)", to: "a", key: "k\($0)", sender: SummaryFixture.bob) }, in: room)
        try await fixture.deliver([.message("b", "second", sender: SummaryFixture.bob)], in: room)
        return ScanRoom(fixture: fixture, room: room)
    }
}

/// A store with its scanned room.
private struct ScanRoom {
    /// The store.
    let fixture: SummaryFixture
    /// The room.
    let room: RoomId
}

/// When an old event changes relative to the redaction of the latest message.
enum OldEventChange: String, CaseIterable, Sendable, CustomStringConvertible {
    /// The old event decrypts in the commit that redacts the latest message.
    case inRedactingCommit
    /// The old event decrypts in a later commit, while the redaction's scan mark is pending.
    case whileScanPending

    /// The case's name.
    var description: String { rawValue }

    /// Redacts `redacted` in `scan`'s room and records `decryption` in the commits this case prescribes.
    fileprivate func apply(_ decryption: TestDecryption, redacting redacted: String, in scan: ScanRoom) async throws {
        let redaction = TestEvent.redaction("r", of: redacted, sender: SummaryFixture.bob)
        switch self {
        case .inRedactingCommit:
            try await scan.fixture.deliver([redaction], in: scan.room, decrypting: [decryption])
        case .whileScanPending:
            try await scan.fixture.deliver([redaction], in: scan.room)
            try await scan.fixture.decrypt(decryption.event, in: scan.room, type: decryption.type, content: decryption.content)
        }
    }
}
