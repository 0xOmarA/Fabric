import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Synchronization
import Testing

/// The new engine's reader on the yardstick's everyday corpus (10,000 messages), with the analyser's stand-in
/// (`ReaderEngine`): its scores and every hard rule, printed for the hand-in.
@Suite(.scratchDirectory, .reportRun)
struct ReaderYardstickReportTests {
    /// The reader's run, made once per process.
    static let run = ProcessOnce {
        let corpus = try await SharedCorpus.corpus(.small)
        let engine = try ReaderEngine.make(corpus)
        let run = try await YardstickRun.measure(engine, on: corpus)
        return (run, engine.gaps.withLock { $0 })
    }

    /// Prints success at 1, nDCG at 10 and every hard rule's count with its first example, and the questions the
    /// reader could not take.
    @Test func theReadersFigures() async throws {
        // Arrange
        let (run, gaps) = try await Self.run.value()

        // Act
        let scores = run.scores()
        let rules = HardRule.allCases.map { ($0, run.violations(of: $0)) }
        let order = run.orderStatements.map { ($0, run.orderViolations(of: $0).count) }

        // Assert
        print("READER yardstick: questions \(scores.questions) successAtOne \(scores.successAtOne) ndcgAtTen \(scores.ndcgAtTen)")
        for (queryClass, classScores) in run.scoresByClass() {
            print(
                "READER class \(queryClass): questions \(classScores.questions) successAtOne \(classScores.successAtOne) ndcgAtTen \(classScores.ndcgAtTen) exact \(classScores.exactSets.right) of \(classScores.exactSets.of)"
            )
        }
        for (rule, violations) in rules {
            print("READER rule \(rule): \(violations.count)\(violations.first.map { " e.g. \($0)" } ?? "")")
        }
        for (statement, count) in order {
            print("READER order \(statement): \(count)")
        }
        for (query, gap) in gaps.sorted(by: { $0.key < $1.key }) {
            print("READER gap \"\(query)\": \(gap)")
        }
        #expect(scores.questions >= 200)
    }
}
