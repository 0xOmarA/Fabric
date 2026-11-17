import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// An incremental batch whose `device_lists` could not be read (audit once-and-order-2, G1-3): its changes are lost,
/// so every tracked user's list is marked to be fetched again; a batch with readable lists marks only the users it
/// names, and one without the section marks none.
@Suite(.scratchDirectory)
struct UnreadableDeviceListsTests {
    /// What the batch said about device lists.
    enum Report: CaseIterable, CustomTestStringConvertible {
        case unreadable
        case readableNamingBob
        case absent

        var testDescription: String {
            switch self {
            case .unreadable: "unreadable"
            case .readableNamingBob: "readable, naming Bob"
            case .absent: "absent"
            }
        }

        /// The key metadata of the batch.
        func metadata() throws -> KeyMetadata {
            let counts = try OneTimeKeyCounts(json: try JSONDocument.parse(Array(#"{"signed_curve25519": 50}"#.utf8)).root)
            let lists: Knowledge<DeviceListChanges> =
                switch self {
                case .unreadable, .absent: .unknown(.notReportedByServer)
                case .readableNamingBob:
                    .known(try DeviceListChanges(json: try JSONDocument.parse(Array(#"{"changed": ["@bob:fabric.test"]}"#.utf8)).root))
                }
            return KeyMetadata(
                deviceLists: lists, oneTimeKeyCounts: .known(counts), unusedFallbackKeyTypes: .known(["signed_curve25519"]),
                deviceListsUnreadable: self == .unreadable)
        }

        /// Which of the own user, Bob and Carol must have a dirty list afterwards.
        var dirty: [Bool] {
            switch self {
            case .unreadable: [true, true, true]
            case .readableNamingBob: [false, true, false]
            case .absent: [false, false, false]
            }
        }
    }

    /// Three tracked users with fresh lists meet an incremental batch; afterwards exactly the users the report calls
    /// for have dirty lists.
    @Test(arguments: Report.allCases)
    func anUnreadableDeviceListsSectionMarksEveryTrackedListDirty(report: Report) async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let users = [unit.own.user, try UserId("@bob:fabric.test"), try UserId("@carol:fabric.test")]
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.track(users, in: &txn)
            let batch = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            let empty = DeviceKeysQueryResult(failedServers: [], devices: [:], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
            _ = try DeviceQueryApplication.apply(empty, to: batch, validation: .never, in: &txn)
        }
        let metadata = try report.metadata()
        let context = IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: 0)
        let before = try await Self.dirty(users, in: unit)
        let ingest = unit.ingest

        // Act
        try await unit.write { txn throws(StoreFailure) in try ingest.applyKeyMetadata(metadata, context: context, in: &txn) }

        // Assert
        #expect(before == [false, false, false])
        #expect(try await Self.dirty(users, in: unit) == report.dirty)
    }

    /// Whether each of `users` is tracked with a dirty list, in `users` order.
    private static func dirty(_ users: [UserId], in unit: CoreUnitStore) async throws -> [Bool] {
        try await unit.read { txn throws(StoreFailure) in
            try users.map { user throws(StoreFailure) -> Bool in
                guard case .interned(let nid) = try txn.lookup(user), case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                    return false
                }
                return record.tracking == .tracked && record.listState == .dirty
            }
        }
    }
}
