import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Wide random histories, settled as the app settles them (`WideUnreadScript`): deletions in every order, edits that
/// add or drop a mention, mentions in threads, broken thread relations, activity lines, a room upgrade, receipts of
/// every kind and of events the Mac does not hold yet, Mark Unread, ignoring, leaving and rejoining, settled pages
/// between live batches. Two oracles that need no model of the rules: after every step the stored counts of the
/// conversation, each thread and the total (unread and mentions) equal a full recount (the projection audit); and after
/// every step that read everything, nothing is unread and nothing mentions the account (the owner's report: a count
/// that reading does not clear).
@Suite(.scratchDirectory)
struct UnreadWideHistoryTests {
    /// Seeds of the histories.
    static let seeds: [UInt64] = Array(1...32)
    /// Steps per history.
    static let steps = 50

    /// One history: every step keeps the counts equal to a recount, and reading everything clears them.
    @Test(arguments: seeds)
    func countsEqualARecountAndReadingClearsThem(seed: UInt64) async throws {
        // Arrange
        var script = try await WideUnreadScript.start(seed: seed)
        var findings: [String] = []

        // Act
        for step in 0..<Self.steps where findings.isEmpty {
            let readEverything = try await script.step()
            guard script.joined else {
                continue
            }
            if try await !script.fixture.auditMatches(WideUnreadScript.room) {
                findings.append("step \(step): the stored counts differ from a recount")
            }
            if readEverything, case .counted(let counts) = try await script.fixture.counts(WideUnreadScript.room) {
                let left = [counts.total, counts.main] + Array(counts.threads.values)
                if left.contains(where: { $0.unread.value > 0 || $0.highlight.value > 0 }) {
                    findings.append("step \(step): read everything, still unread \(counts.total.unread.value), mentions \(counts.total.highlight.value)")
                }
            }
        }

        // Assert
        #expect(findings.isEmpty, "seed \(seed): \(findings.first ?? "") after \(script.trace.joined(separator: " | "))")
    }
}
