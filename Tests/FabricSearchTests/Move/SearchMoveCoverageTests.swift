import FabricCore
import FabricSearch
import FabricStore
import Testing

/// What the move tells the gate (`docs/research/search-spec-proposal.md#the-search-engine-contract`, the lead's rule of 2026-11-17 14:02),
/// and when the move's next step may run.
struct SearchMoveCoverageTests {
    /// The rows of a file whose move began: one conversation done, one walked half way, one not started.
    static let state = SearchMoveState(
        salt: [9],
        conversations: [
            TestIDs.room("done"): SearchMoveProgress(below: try? EventNid(1), done: true, toMove: 30, moved: 30),
            TestIDs.room("half"): SearchMoveProgress(below: try? EventNid(40), done: false, toMove: 30, moved: 12),
            TestIDs.room("waiting"): SearchMoveProgress(below: try? EventNid(90), done: false, toMove: 30, moved: 0),
        ], moved: false)

    /// A conversation is covered when its row is done, never half way or before its walk; a conversation with no row
    /// (first seen after the move began) is covered; a conversation with a coverage gap never is.
    @Test func aConversationIsCoveredOnlyWhenItsRowIsDoneOrItHasNone() {
        // Arrange
        func single(_ name: String) -> SearchScope { .rooms(SearchRooms(single: TestIDs.room(name))) }

        // Act
        let covered = ["done", "half", "waiting", "new"].map {
            SearchMoveCoverage.covers(single($0), visible: .everything, state: Self.state, gaps: [])
        }
        let withGap = SearchMoveCoverage.covers(single("done"), visible: .everything, state: Self.state, gaps: [TestIDs.room("done")])

        // Assert
        #expect(covered == [true, false, false, true])
        #expect(!withGap)
    }

    /// The whole account is covered only when every row is done and no conversation has a gap, or once the store says
    /// this file is moved; a program that may see only done conversations is covered before that.
    @Test func theAccountIsCoveredWhenEveryRowIsDone() {
        // Arrange
        let allDone = SearchMoveState(salt: [9], conversations: [TestIDs.room("done"): SearchMoveProgress(below: try? EventNid(1), done: true, toMove: 30, moved: 30)], moved: false)
        let moved = SearchMoveState(salt: [9], conversations: [:], moved: true)

        // Act
        let partly = SearchMoveCoverage.covers(.account, visible: .everything, state: Self.state, gaps: [])
        let done = SearchMoveCoverage.covers(.account, visible: .everything, state: allDone, gaps: [])
        let gap = SearchMoveCoverage.covers(.account, visible: .everything, state: allDone, gaps: [TestIDs.room("elsewhere")])
        let afterMoved = SearchMoveCoverage.covers(.account, visible: .everything, state: moved, gaps: [])
        let program = SearchMoveCoverage.covers(.account, visible: .only([TestIDs.room("done")]), state: Self.state, gaps: [])

        // Assert
        #expect([partly, done, gap, afterMoved, program] == [false, true, false, true, true])
    }

    /// Before the move's first transaction on a file nothing is covered, not even a conversation with no row.
    @Test func nothingIsCoveredBeforeTheMoveBegins() {
        // Arrange
        let fresh = SearchMoveState(salt: [3], conversations: [:], moved: false)

        // Act
        let account = SearchMoveCoverage.covers(.account, visible: .everything, state: fresh, gaps: [])
        let one = SearchMoveCoverage.covers(.rooms(SearchRooms(single: TestIDs.room("any"))), visible: .everything, state: fresh, gaps: [])

        // Assert
        #expect(!account)
        #expect(!one)
    }

    /// The progress the note states ("Still preparing search: N% …") is the documents the file holds over those and the
    /// walk events still to move, never the walk's own share (A138: 1,300 documents searchable, 600 of them by the walk,
    /// read "60%" of the walk where 1,300 of 1,700 are searchable); a done conversation has none left (a message
    /// redacted since the count is never written) and none has fewer than none; none once the file is moved or before
    /// its move began.
    @Test func progressIsTheFilesDocumentsOverThoseAndTheWalkLeft() {
        // Arrange
        let partway = SearchMoveState(
            salt: [9],
            conversations: [
                TestIDs.room("big"): SearchMoveProgress(below: try? EventNid(10), done: false, toMove: 900, moved: 500),
                TestIDs.room("small"): SearchMoveProgress(below: nil, done: true, toMove: 100, moved: 97),
                TestIDs.room("grew"): SearchMoveProgress(below: try? EventNid(3), done: false, toMove: 0, moved: 4),
            ], moved: false)

        // Act
        let figures = [partway, SearchMoveState(salt: [9], conversations: [:], moved: true), SearchMoveState(salt: [9], conversations: [:], moved: false)]
            .map { $0.preparing(indexed: 1_300) }

        // Assert
        #expect(figures == [SearchPreparing(searchable: 1_300, total: 1_700), nil, nil])
    }

    /// The pace: at once on mains power with nobody typing; after the rest of 2 s since the last keystroke; on battery
    /// a second's rest before each step, at once after it; nothing while a search runs, in Low Power Mode or at a
    /// serious thermal state.
    @Test func theMovesPaceFollowsPowerTypingAndSearches() {
        // Arrange
        let cases: [(SearchMoveConditions, Bool, SearchMoveTiming)] = [
            (SearchMoveConditions(power: .mains, sinceInput: .seconds(60), searching: false), false, .now),
            (SearchMoveConditions(power: .mains, sinceInput: nil, searching: false), false, .now),
            (SearchMoveConditions(power: .mains, sinceInput: .milliseconds(500), searching: false), true, .after(.milliseconds(1_500))),
            (SearchMoveConditions(power: .battery, sinceInput: .seconds(60), searching: false), false, .after(.seconds(1))),
            (SearchMoveConditions(power: .battery, sinceInput: .seconds(60), searching: false), true, .now),
            (SearchMoveConditions(power: .mains, sinceInput: .seconds(60), searching: true), true, .held),
            (SearchMoveConditions(power: .lowPower, sinceInput: .seconds(60), searching: false), true, .held),
            (SearchMoveConditions(power: .thermallyLimited, sinceInput: nil, searching: false), true, .held),
        ]

        // Act
        let timings = cases.map { SearchMovePace.next($0.0, rested: $0.1) }

        // Assert
        #expect(timings == cases.map(\.2))
    }
}
