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
    static let room = TestIDs.room("cut")

    /// Past the cap the record carries `cut` and its field token, once; under it neither; an edit that brings the
    /// message under the cap clears it. Fails if the writer drops the analyser's cut (the deliberate mistake: the
    /// tokens taken without the cut).
    @Test func aMessagePastACapIsMarkedOnceAndOneUnderIsNot() async throws {
        let harness = try await SearchFileHarness.make()
        let long = TestEvent.text("long", String(repeating: "a", count: 300), at: 1_700_000_000_000)
        let short = TestEvent.text("short", "one two three", at: 1_700_000_001_000)
        let edit = TestEvent.edit("long-edit", of: long, body: "now short", at: 1_700_000_002_000)

        try await harness.receive([long, short], in: Self.room)
        let marked = try await harness.events(withField: .kind(.cut))
        let longKinds = try await harness.record(long)?.kinds
        let shortKinds = try await harness.record(short)?.kinds
        try await harness.store.edit(long, with: edit, in: Self.room)
        try await harness.drain()

        #expect(marked == [long.id.rawValue])
        #expect(longKinds?.contains(.cut) == true)
        #expect(shortKinds?.contains(.cut) == false)
        #expect(try await harness.events(withField: .kind(.cut)).isEmpty)
        #expect(try await harness.record(long)?.kinds.contains(.cut) == false)
        await harness.close()
    }
}
