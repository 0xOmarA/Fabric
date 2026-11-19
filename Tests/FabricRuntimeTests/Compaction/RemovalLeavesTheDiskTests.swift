import FabricAPI
import FabricCore
import FabricProtocol
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// What a removal leaves on disk (DC 16 "Removals leave the disk"; the lead's order of 2026-11-17 after
/// `.build/reviews/what-a-removal-leaves-on-disk.md`): read from the raw bytes of the store file and its write-ahead
/// log, never from the tables, since the fault was text gone from every row and still in the files. Each removed text is
/// a marker no other row holds, and each test first finds the marker where it was, so the scan reads where the text
/// lay.
@Suite(.scratchDirectory)
struct RemovalLeavesTheDiskTests {
    /// The room.
    static let room = try! RoomId("!removal:example.org")
    /// A short message's marker: it fits in its b-tree page.
    static let short = "MARKERSHORTWORDS"
    /// A long message's marker, after 9 KB of other words: it lies on an overflow page, which a delete frees.
    static let long = "MARKERLONGTAIL"
    /// A reaction's key.
    static let key = "MARKERKEYCHOSEN"

    /// A deleted short message and a deleted long one leave no byte of their text in the store file once their pages
    /// are written back: `secure_delete` zeroes what the deletion freed, in the page and on the overflow pages it put
    /// on the freelist. Fails without `secure_delete` (the short text stays in its page) and with `FAST` (the long
    /// message's tail stays on its freed overflow page).
    @Test func aDeletedMessageLeavesNoByteInTheStoreFile() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "removal-file")
        try await store.join(Self.room)
        try await store.syncBatches(
            [
                TestEvent.message("$short", body: "a few words \(Self.short)", at: 1_700_000_100_000),
                TestEvent.message("$long", body: String(repeating: "filler words ", count: 700) + Self.long, at: 1_700_000_100_001),
            ], prefix: "m", in: Self.room)
        let checkpointer = WALCheckpointer(writer: store.writer, profile: .host)
        #expect(try await checkpointer.truncate() == .truncated)
        let before = Self.copies(of: [Self.short, Self.long], in: store)

        // Act
        try await Self.delete(["$short", "$long"], in: store)
        let folded = try await checkpointer.truncate()
        let after = Self.copies(of: [Self.short, Self.long], in: store)
        await store.release()

        // Assert
        #expect(before.file[Self.short, default: 0] > 0 && before.file[Self.long, default: 0] > 0, "the scan found the texts before: \(before)")
        #expect(folded == .truncated)
        #expect(after.file.values.allSatisfy { $0 == 0 }, "a deleted text is still in the store file: \(after.file)")
        #expect(after.log.values.allSatisfy { $0 == 0 }, "a deleted text is still in the log: \(after.log)")
    }

    /// A deletion's commit leaves the earlier page images, the text among them, in the write-ahead log; the owner's fold
    /// empties it `gather` after the commit, on the manual clock, and deletes its marks. Before `gather` nothing is
    /// truncated. Fails if the deletion marks nothing for the fold (the log keeps the text until a compaction run) or
    /// if the fold ran before its time.
    @Test func aDeletionEmptiesTheLogWithinTheGatherTime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await CompactionStore.make(named: "removal-fold")
        try await store.join(Self.room)
        try await store.syncBatches([TestEvent.message("$short", body: "a few words \(Self.short)", at: 1_700_000_100_000)], prefix: "m", in: Self.room)
        try await Self.delete(["$short"], in: store)
        let fold = Self.fold(of: store, time: time)
        let inLog = Self.copies(of: [Self.short], in: store).log[Self.short, default: 0]

        // Act
        let wake = try await fold.look()
        let early = Self.copies(of: [Self.short], in: store).log[Self.short, default: 0]
        await time.advance(by: RemovalFold.gather)
        let next = try await fold.look()
        let after = Self.copies(of: [Self.short], in: store)
        let marks = try await Self.marks(in: store)
        await store.release()

        // Assert
        #expect(inLog > 0, "the deletion's log held the text")
        #expect(wake == ClockReading(sinceOrigin: .zero).advanced(by: RemovalFold.gather))
        #expect(early > 0, "nothing is folded before the gather time")
        #expect(next == nil)
        #expect(after.log.values.allSatisfy { $0 == 0 } && after.file.values.allSatisfy { $0 == 0 }, "\(after)")
        #expect(Self.logSize(of: store) == 0)
        #expect(marks == 0)
    }

    /// A reader that holds the log keeps the fold from truncating it: the attempt is deferred, the marks stay, the next
    /// look is `retry` later, and the attempt after the reader let go empties the log. Fails if a deferred attempt were
    /// taken for a fold (the marks would go and the text stay in the log).
    @Test func aReaderHoldingTheLogDefersTheFoldUntilItLetsGo() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await CompactionStore.make(named: "removal-reader")
        try await store.join(Self.room)
        try await store.syncBatches([TestEvent.message("$short", body: "a few words \(Self.short)", at: 1_700_000_100_000)], prefix: "m", in: Self.room)
        try await Self.delete(["$short"], in: store)
        let fold = Self.fold(of: store, time: time)
        let reader = try SQLiteConnection(path: store.store.paths.store.path(percentEncoded: false), mode: .readOnly)
        try reader.execute("BEGIN; SELECT count(*) FROM event_ref;")

        // Act
        _ = try await fold.look()
        await time.advance(by: RemovalFold.gather)
        let held = try await fold.look()
        let heldText = Self.copies(of: [Self.short], in: store).log[Self.short, default: 0]
        let heldMarks = try await Self.marks(in: store)
        try reader.execute("COMMIT;")
        reader.close()
        await time.advance(by: RemovalFold.retry)
        let released = try await fold.look()
        let after = Self.copies(of: [Self.short], in: store)
        let marks = try await Self.marks(in: store)
        await store.release()

        // Assert
        #expect(held == ClockReading(sinceOrigin: .zero).advanced(by: RemovalFold.gather + RemovalFold.retry))
        #expect(heldText > 0, "the held log keeps the text")
        #expect(heldMarks > 0, "a deferred fold keeps its marks")
        #expect(released == nil)
        #expect(after.log.values.allSatisfy { $0 == 0 }, "\(after)")
        #expect(marks == 0)
    }

    /// The marks are durable: a fold that starts on a store whose last owner ended before it folded (a quit, a kill, a
    /// yield) folds at its first look's gather time, with no commit to wake it.
    @Test func theNextOwnerFoldsWhatTheLastOneLeftMarked() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await CompactionStore.make(named: "removal-next")
        try await store.join(Self.room)
        try await store.syncBatches([TestEvent.message("$short", body: "a few words \(Self.short)", at: 1_700_000_100_000)], prefix: "m", in: Self.room)
        try await Self.delete(["$short"], in: store)
        let marksLeft = try await Self.marks(in: store)
        let next = Self.fold(of: store, time: time)

        // Act
        let wake = try await next.look()
        await time.advance(by: RemovalFold.gather)
        _ = try await next.look()
        let after = Self.copies(of: [Self.short], in: store)
        await store.release()

        // Assert
        #expect(marksLeft == 1)
        #expect(wake != nil)
        #expect(after.log.values.allSatisfy { $0 == 0 }, "\(after)")
    }

    /// A removed reaction leaves no byte of its key in the store file or the log once the fold ran. Fails without
    /// `secure_delete` or without the fold.
    @Test func aRemovedReactionLeavesNoByteOfItsKey() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await CompactionStore.make(named: "removal-reaction")
        try await store.join(Self.room)
        try await store.syncBatches(
            [
                TestEvent.message("$liked", body: "liked words", at: 1_700_000_100_000),
                TestEvent(
                    id: "$reaction", sender: CompactionStore.alice, type: "m.reaction",
                    content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$liked","key":"\#(Self.key)"}}"#, timestamp: 1_700_000_100_001),
            ], prefix: "m", in: Self.room)
        let before = Self.copies(of: [Self.key], in: store)
        try await Self.delete(["$reaction"], in: store)
        let fold = Self.fold(of: store, time: time)

        // Act
        _ = try await fold.look()
        await time.advance(by: RemovalFold.gather)
        _ = try await fold.look()
        let after = Self.copies(of: [Self.key], in: store)
        await store.release()

        // Assert
        #expect(before.file[Self.key, default: 0] + before.log[Self.key, default: 0] > 0, "the scan found the key before")
        #expect(after.file.values.allSatisfy { $0 == 0 } && after.log.values.allSatisfy { $0 == 0 }, "\(after)")
    }

    /// An edit that replaces a message's text marks the fold too, and the fold empties the log. The original keeps its
    /// text in its own row, as on the server: an edit adds a version, it removes none. Fails if an edit marks nothing.
    @Test func anEditEmptiesTheLogToo() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await CompactionStore.make(named: "removal-edit")
        try await store.join(Self.room)
        try await store.syncBatches([TestEvent.message("$first", body: "first words", at: 1_700_000_100_000)], prefix: "m", in: Self.room)
        _ = try await WALCheckpointer(writer: store.writer, profile: .host).truncate()
        try await store.syncBatches([TestEvent.edit("$edit", of: "$first", body: "second words", at: 1_700_000_100_001)], prefix: "e", in: Self.room)
        let marks = try await Self.marks(in: store)
        let fold = Self.fold(of: store, time: time)
        let logBefore = Self.logSize(of: store)

        // Act
        _ = try await fold.look()
        await time.advance(by: RemovalFold.gather)
        _ = try await fold.look()
        let logAfter = Self.logSize(of: store)
        await store.release()

        // Assert
        #expect(marks == 1)
        #expect(logBefore > 0)
        #expect(logAfter == 0)
    }

    /// Deletes `events` of `room` as a sync would: Alice's redactions, then DC 8.7 in one write.
    static func delete(_ events: [String], in store: CompactionStore, room: RoomId = RemovalLeavesTheDiskTests.room) async throws {
        let redactions = events.enumerated().map { index, target in
            TestEvent.redaction("$r\(index)\(target.dropFirst())", of: target, at: 1_700_000_200_000 + Int64(index))
        }
        try await store.syncBatches(redactions, prefix: "r" + events.joined().filter(\.isLetter), in: room)
        let ids = try redactions.map { try EventId($0.id) }
        try await store.write { txn throws(StoreFailure) in
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: ids, room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
        }
    }

    /// The owner's fold of `store` on `time`.
    static func fold(of store: CompactionStore, time: ManualTimeSource) -> RemovalFold {
        RemovalFold(
            writer: store.writer, readers: store.readers, feed: ChangeFeed(), checkpointer: WALCheckpointer(writer: store.writer, profile: .host),
            time: time.timeSource)
    }

    /// The fold's marks waiting.
    static func marks(in store: CompactionStore) async throws -> Int {
        try await store.read { snapshot throws(StoreFailure) in try JobMarks.next(job: RemovalFold.job, limit: 100, in: snapshot).count }
    }

    /// How many times each of `markers` occurs in the store file's bytes and in its log's.
    static func copies(of markers: [String], in store: CompactionStore) -> (file: [String: Int], log: [String: Int]) {
        let path = store.store.paths.store.path(percentEncoded: false)
        let file = FileManager.default.contents(atPath: path) ?? Data()
        let log = FileManager.default.contents(atPath: path + "-wal") ?? Data()
        var inFile: [String: Int] = [:]
        var inLog: [String: Int] = [:]
        for marker in markers {
            inFile[marker] = occurrences(of: marker, in: file)
            inLog[marker] = occurrences(of: marker, in: log)
        }
        return (inFile, inLog)
    }

    /// The size of the store's log file, 0 when there is none.
    static func logSize(of store: CompactionStore) -> Int {
        FileManager.default.contents(atPath: store.store.paths.store.path(percentEncoded: false) + "-wal")?.count ?? 0
    }

    /// How many times `marker`'s bytes occur in `data`.
    static func occurrences(of marker: String, in data: Data) -> Int {
        let needle = Data(marker.utf8)
        var count = 0
        var start = data.startIndex
        while let found = data.range(of: needle, in: start..<data.endIndex) {
            count += 1
            start = found.upperBound
        }
        return count
    }
}
