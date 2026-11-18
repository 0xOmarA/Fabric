import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The writer's use facts (point 4), sign-out (point 1) and the stored forms' rebuild (point 5).
@Suite(.scratchDirectory)
struct SearchFileUseAndFormsTests {
    /// The room.
    static let room = TestIDs.room("uses")

    /// Twelve openings of a conversation keep the ten newest, newest first, whatever order they are recorded in; a
    /// send and a reply keep the latest time. Fails if openings grow without bound, the oldest are kept, or an older
    /// send replaces a newer one.
    @Test func usesKeepTheTenNewestOpenings() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let times: [Int64] = [5, 1, 12, 3, 9, 7, 11, 2, 10, 4, 8, 6].map { 1_700_000_000_000 + $0 }

        // Act
        for time in times {
            try await harness.live.recordUse(.openedConversation(Self.room, atMs: time))
            try await harness.live.recordUse(.openedPerson(SearchStore.bob, atMs: time))
        }
        try await harness.live.recordUse(.sent(Self.room, atMs: 200))
        try await harness.live.recordUse(.sent(Self.room, atMs: 100))
        try await harness.live.recordUse(.replied(to: SearchStore.bob, atMs: 300))

        // Assert
        let uses = try await harness.uses()
        let newestTen = times.sorted(by: >).prefix(10).map { $0 }
        #expect(uses.conversationOpenings == newestTen)
        #expect(uses.personOpenings == newestTen)
        #expect(uses.lastSent == 200)
        #expect(uses.lastReplied == 300)
        #expect(uses.lastOpened == [newestTen.first, newestTen.first])
        #expect(harness.live.counters.counts.uses == 27)
        await harness.close()
    }

    /// Sign-out leaves no row in any table of the search file and no byte of a message's text or of its tokens in the
    /// file or its log, read before the file is closed (closing would delete the log whatever sign-out did). Fails if a table is left (the use facts, the meta values) or freed pages keep the text
    /// (the deliberate mistake: the freed pages not given back).
    @Test func signOutLeavesNoRowAndNoText() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let words = ["zanzibarquokka", "pelicanfjord"]
        try await harness.receive(
            (0..<200).map { TestEvent.text("secret-\($0)", "\(words[0]) number \($0) beside \(words[1])", at: 1_700_000_000_000 + Int64($0)) },
            in: Self.room)
        try await harness.live.recordUse(.openedConversation(Self.room, atMs: 1))

        // Act
        try await harness.live.signOut()
        let file = harness.fileURL
        var bytes = Data()
        for suffix in ["", "-wal"] {
            bytes += (try? Data(contentsOf: URL(filePath: file.path(percentEncoded: false) + suffix))) ?? Data()
        }
        let rows = try await harness.rowCounts()
        await harness.close()

        // Assert
        #expect(rows.values.allSatisfy { $0 == 0 }, "\(rows)")
        for word in words {
            #expect(bytes.range(of: Data(word.utf8)) == nil, "\(word) is still in the file")
            #expect(bytes.range(of: Data(HexTokenEncoding.hex(word).utf8)) == nil, "the token of \(word) is still in the file")
        }
        #expect(bytes.count > 0)
    }

    /// A new system build changes word forms: at the next open the stored forms are owed, a chunk at a time newest
    /// first; a refresh cut short resumes below its last chunk after a relaunch, and when it ends every record's
    /// tokens are the new analyser's and the file names the new build. Fails if the cursor is not kept with each chunk
    /// (the deliberate mistake: the refresh starts over after a relaunch) or a record keeps its old forms.
    @Test func newSystemBuildRecomputesTheFormsResumably() async throws {
        // Arrange
        let old = WriterStandInAnalyzer(revision: AnalyzerRevision(fabric: 1, systemBuild: "test-build-1"))
        let new = WriterStandInAnalyzer(revision: AnalyzerRevision(fabric: 1, systemBuild: "test-build-2"))
        let first = try await SearchFileHarness.make(analyzer: old)
        let root = first.store.root
        try await first.receive((0..<5).map { TestEvent.text("form-\($0)", "pages \($0) of reports", at: 1_700_000_000_000 + Int64($0)) }, in: Self.room)
        var firstState = SearchFormsState.owed(below: Int64.max)
        for _ in 0..<10 where firstState != .current {
            firstState = try await first.live.refreshForms()
        }
        await first.close()

        // Act
        let second = try await SearchFileHarness.open(root: root, analyzer: new)
        let owedAtOpen = try await second.live.formsState()
        let afterOneChunk = try await second.live.refreshForms(chunk: 2)
        await second.close()
        let third = try await SearchFileHarness.open(root: root, analyzer: new)
        let afterRelaunch = try await third.live.formsState()
        var chunks = 0
        var finished = false
        for _ in 0..<10 where !finished {
            if try await third.live.refreshForms(chunk: 2) == .current {
                finished = true
            } else {
                chunks += 1
            }
        }

        // Assert
        #expect(firstState == .current)
        #expect(finished)
        #expect(owedAtOpen == .owed(below: Int64.max))
        guard case .owed(let below) = afterOneChunk else {
            Issue.record("the first chunk ended the refresh")
            return
        }
        #expect(afterRelaunch == .owed(below: below))
        #expect(chunks == 2)
        let records = try await third.records()
        let dump = try await third.indexDump()
        for record in records {
            #expect(dump[record.key]?["t"] == Set(new.document(UserText(record.text)).map(\.stored)))
        }
        #expect(try await third.events(withWord: "report", mark: .form).isEmpty)
        #expect(try await third.events(withWord: "page", mark: .form).isEmpty)
        await third.close()
    }
}
