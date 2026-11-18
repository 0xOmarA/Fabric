import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A message the analyser cuts (text, words or tokens past its limits) is written with the kind `cut`, so the results
/// page counts it ("1 message is too long to search to its end."); a message under every limit is not.
@Suite(.scratchDirectory)
struct SearchFileCutTests {
    /// The room.
    static let room = TestIDs.room("cut")

    /// Past the cap the record carries `cut` and its field token, once; under it neither; an edit that brings the
    /// message under the cap clears it. Fails if the writer drops the analyser's cut (the deliberate mistake: the
    /// tokens taken without the cut).
    @Test func aMessagePastACapIsMarkedOnceAndOneUnderIsNot() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make(analyzer: WriterStandInAnalyzer(wordCap: 5))
        let long = TestEvent.text("long", "one two three four five six seven eight", at: 1_700_000_000_000)
        let short = TestEvent.text("short", "one two three", at: 1_700_000_001_000)
        let edit = TestEvent.edit("long-edit", of: long, body: "now short", at: 1_700_000_002_000)

        // Act
        try await harness.receive([long, short], in: Self.room)
        let marked = try await harness.events(withField: .kind(.cut))
        let longKinds = try await harness.record(long)?.kinds
        let shortKinds = try await harness.record(short)?.kinds
        try await harness.store.edit(long, with: edit, in: Self.room)
        try await harness.drain()

        // Assert
        #expect(marked == [long.id.rawValue])
        #expect(longKinds?.contains(.cut) == true)
        #expect(shortKinds?.contains(.cut) == false)
        #expect(try await harness.events(withWord: "eight").isEmpty)
        #expect(try await harness.events(withField: .kind(.cut)).isEmpty)
        #expect(try await harness.record(long)?.kinds.contains(.cut) == false)
        await harness.close()
    }

    /// A kind that changes after indexing (a reaction) keeps `cut` on a cut message, and the same kinds again write
    /// nothing. Fails if a kind change drops the analyser's cut, or rewrites the row every time because the stored
    /// kinds hold `cut` and the change's do not (the deliberate mistake: comparing the kinds with `cut`).
    @Test func aKindChangeKeepsTheCutAndTheSameKindsWriteNothing() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make(analyzer: WriterStandInAnalyzer(wordCap: 5))
        let long = TestEvent.text("long-reacted", "one two three four five six seven eight", at: 1_700_000_000_000)
        try await harness.receive([long], in: Self.room)
        let writer = SearchFileWriter(encoding: HexTokenEncoding(), analyzer: harness.analyzer)
        var changes = SearchFileChangeSet()
        try changes.setKinds(SearchMessageKinds([.reaction]), of: long.id)
        let set = changes

        // Act
        let first = try await harness.file.write { txn throws(StoreFailure) in try writer.apply(set, in: &txn) }
        let second = try await harness.file.write { txn throws(StoreFailure) in try writer.apply(set, in: &txn) }

        // Assert
        let kinds = try await harness.record(long)?.kinds
        #expect(first.kindsChanged == 1)
        #expect(second.kindsChanged == 0)
        #expect(kinds?.contains(.reaction) == true)
        #expect(kinds?.contains(.cut) == true)
        #expect(try await harness.events(withField: .kind(.cut)) == [long.id.rawValue])
        await harness.close()
    }
}
