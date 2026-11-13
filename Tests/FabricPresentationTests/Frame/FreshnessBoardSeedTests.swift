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
    /// A seeded account reads what its store alone shows (`catchingUp` since the commit it was read at for a loaded
    /// store, `neverLoaded` for one whose first sync never committed), as an answering standing; the runtime's report
    /// through the board's `FreshnessReporting` replaces it, and a later seed changes nothing; an account nothing was
    /// seeded or reported for reads `neverLoaded`.
    @Test func seedIsReadUntilTheRuntimeReportsAndNeverReplacesAReport() throws {
        // Arrange
        let board = FreshnessBoard()
        let reporting: any FreshnessReporting = board
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let fresh = try AccountKey("00112233445566778899aabbccddeeff")
        let other = try AccountKey("fedcba9876543210fedcba9876543210")
        let commit = try CommitSeq(4)

        // Act
        board.seed(.loaded(at: commit), for: account)
        board.seed(.neverLoaded, for: fresh)
        let seeded = board.standing(of: account)
        let seededFreshness = board.freshness(of: account)
        reporting.report(.answering(.live), for: account)
        let reported = board.freshness(of: account)
        board.seed(.loaded(at: commit), for: account)
        let reseeded = board.freshness(of: account)

        // Assert
        #expect(seeded == .answering(.catchingUp(since: commit)))
        #expect(seededFreshness == .catchingUp(since: commit))
        #expect(board.standing(of: fresh) == .answering(.neverLoaded))
        #expect(reported == .live)
        #expect(reseeded == .live)
        #expect(board.freshness(of: other) == .neverLoaded)
        #expect(board.standing(of: other) == .answering(.neverLoaded))
    }

    /// The bootstrap's standing a runtime reports through the board's `FreshnessReporting` is held per account beside
    /// the stream's: `fetching` until a report, `serverSlow` once the job reported it (the stream's standing untouched),
    /// `fetching` again once a snapshot was applied; another account keeps its own.
    @Test func boardHoldsTheBootstrapStandingBesideTheStreams() throws {
        // Arrange
        let board = FreshnessBoard()
        let reporting: any FreshnessReporting = board
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let other = try AccountKey("fedcba9876543210fedcba9876543210")
        reporting.report(.answering(.live), for: account)

        // Act
        let before = board.bootstrap(of: account)
        reporting.report(BootstrapStanding.serverSlow, for: account)
        let slow = board.bootstrap(of: account)
        let stream = board.standing(of: account)
        let elsewhere = board.bootstrap(of: other)
        reporting.report(BootstrapStanding.fetching, for: account)
        let after = board.bootstrap(of: account)

        // Assert
        #expect(before == .fetching)
        #expect(slow == .serverSlow)
        #expect(stream == .answering(.live))
        #expect(elsewhere == .fetching)
        #expect(after == .fetching)
    }

    /// Each standing a runtime reports is held as it is, and lists read its freshness: an answering or troubled standing
    /// reads the engine's freshness, each of its three values, and both offline causes read `offline`.
    @Test func boardHoldsEachStandingAndListsReadItsFreshness() throws {
        // Arrange
        let board = FreshnessBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let since = try CommitSeq(6)
        let standings: [StreamStanding] = [
            .answering(.live), .serverTrouble(.live), .answering(.catchingUp(since: since)), .serverTrouble(.neverLoaded), .serverUnreachable, .noPath,
        ]

        // Act
        let read = standings.map { standing in
            board.report(standing, for: account)
            return BoardReading(standing: board.standing(of: account), freshness: board.freshness(of: account))
        }

        // Assert
        #expect(read.map(\.standing) == standings)
        #expect(read.map(\.freshness) == [.live, .live, .catchingUp(since: since), .neverLoaded, .offline, .offline])
    }
}

/// What the board read for one account after a report.
struct BoardReading: Equatable {
    /// The standing.
    let standing: StreamStanding
    /// The freshness lists read.
    let freshness: StreamFreshness
}
