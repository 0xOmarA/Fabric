import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import Testing

/// The freshness board as the composition and the runtime feed it (ES 1.8.3, DC 6.3; CR-W13-164, CR-W13-169): the
/// composition's seed from the store is what an account reads until its runtime reports, and a seed never replaces a
/// report, so a session opened after the runtime reported shows the runtime's freshness, not the store's older view;
/// lists read each standing's freshness, and the footer the standing itself.
struct FreshnessBoardSeedTests {
    /// A seeded account reads its seed, the runtime's report through the board's `FreshnessReporting` replaces it, and a
    /// later seed changes nothing; another account still reads `neverLoaded`.
    @Test func seedIsReadUntilTheRuntimeReportsAndNeverReplacesAReport() throws {
        // Arrange
        let board = FreshnessBoard()
        let reporting: any FreshnessReporting = board
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let other = try AccountKey("fedcba9876543210fedcba9876543210")
        let stored = StreamFreshness.catchingUp(since: try CommitSeq(4))

        // Act
        board.seed(stored, for: account)
        let seeded = board.freshness(of: account)
        reporting.report(.answering(.live), for: account)
        let reported = board.freshness(of: account)
        board.seed(stored, for: account)
        let reseeded = board.freshness(of: account)

        // Assert
        #expect(seeded == stored)
        #expect(reported == .live)
        #expect(reseeded == .live)
        #expect(board.freshness(of: other) == .neverLoaded)
        #expect(board.standing(of: other) == .answering(.neverLoaded))
    }

    /// Each standing a runtime reports is held as it is, and lists read its freshness: server trouble keeps the
    /// engine's freshness, and both offline causes read `offline`.
    @Test func boardHoldsEachStandingAndListsReadItsFreshness() throws {
        // Arrange
        let board = FreshnessBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let standings: [StreamStanding] = [.answering(.live), .serverTrouble(.live), .serverUnreachable, .noPath]

        // Act
        let read = standings.map { standing in
            board.report(standing, for: account)
            return BoardReading(standing: board.standing(of: account), freshness: board.freshness(of: account))
        }

        // Assert
        #expect(read.map(\.standing) == standings)
        #expect(read.map(\.freshness) == [.live, .live, .offline, .offline])
    }
}

/// What the board read for one account after a report.
struct BoardReading: Equatable {
    /// The standing.
    let standing: StreamStanding
    /// The freshness lists read.
    let freshness: StreamFreshness
}
